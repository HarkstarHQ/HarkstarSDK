// Runs the conformance scenarios against the reference client.
//
//   node conformance/runner/run.mjs              every scenario
//   node conformance/runner/run.mjs retry        those whose file name contains "retry"
//
// A real library runs the same scenario files through its own driver, in its own test framework,
// against the same fake server; this is the reference for what that driver does. See
// conformance/README.md.

import { readdirSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { createFakeServer, userHash } from "../server/server.mjs"
import { ReferenceClient } from "../reference-client/client.mjs"
import { matches } from "./match.mjs"

const here = dirname(fileURLToPath(import.meta.url))
const SCENARIOS = join(here, "..", "scenarios")
const START = Date.parse("2026-11-10T08:00:00.000Z")

const DEVICE = {
  platform: "ios",
  appVersion: "3.1.0",
  osVersion: "18.1",
  model: "iPhone16,2",
  locale: "bn-BD",
  timezone: "Asia/Dhaka",
}

async function runScenario(scenario, endpoint, control) {
  await control("POST", "/_control/reset")
  await control("POST", "/_control/scenario", scenario.server ?? {})

  const clock = { t: START, now() { return this.t } }
  const disk = {}
  const config = (overrides = {}) => ({
    apiKey: "pk_live_test_key",
    endpoint,
    clock,
    disk,
    device: DEVICE,
    ...scenario.config,
    ...overrides,
  })

  let client = null
  const failures = []

  for (const [i, step] of scenario.steps.entries()) {
    const [name, arg] = Object.entries(step)[0]
    try {
      switch (name) {
        case "start":
          try {
            client = new ReferenceClient(config(arg ?? {}))
            await client.start()
            if (step.expect_error) failures.push(`step ${i}: expected start to fail with ${step.expect_error}`)
          } catch (error) {
            if (step.expect_error !== error.code) throw error
          }
          break
        case "restart":
          client = new ReferenceClient(config(arg ?? {}))
          await client.start()
          break
        case "launch_in_background":
          // The process started to deliver a push or a background fetch — not a start (contract §7).
          client = new ReferenceClient(config(arg ?? {}))
          await client.start({ inBackground: true })
          break
        case "track":
          await client.track(arg.event, arg.properties)
          break
        case "track_many":
          for (let n = 0; n < arg.count; n++) await client.track(arg.event ?? "item", { n, ...(arg.properties ?? {}) })
          break
        case "screen":
          await client.screen(arg.name, arg.properties)
          break
        case "identify":
          await client.identify(arg.user_id, arg.traits, arg.user_hash === "valid" ? userHash(arg.user_id) : arg.user_hash)
          break
        case "reset":
          await client.reset()
          break
        case "set_push_token":
          await client.setPushToken(arg)
          break
        case "notification_opened":
          await client.handleNotificationOpened(arg.data ?? {}, arg.message_id ?? null)
          break
        case "flush":
          await client.flush()
          break
        case "background":
          await client.background()
          break
        case "foreground":
          await client.foreground()
          break
        case "opt_out":
          client.optOut()
          break
        case "opt_in":
          await client.optIn()
          break
        case "advance":
          // In one-second steps, so anything due in between happens when it is due.
          for (let s = 0; s < arg; s++) {
            clock.t += 1000
            await client.tick()
          }
          break
        case "expect_request_within": {
          // Up to N seconds, one at a time, until the next request arrives: how a retry whose wait
          // carries jitter is asserted without fixing the jitter.
          const before = (await control("GET", "/_control/requests")).length
          let arrived = false
          for (let s = 0; s < arg && !arrived; s++) {
            clock.t += 1000
            await client.tick()
            arrived = (await control("GET", "/_control/requests")).length > before
          }
          if (!arrived) failures.push(`step ${i}: no request within ${arg} seconds`)
          break
        }
        case "assert_requests": {
          const requests = await control("GET", "/_control/requests")
          if (requests.length !== arg) failures.push(`step ${i}: expected ${arg} requests so far, got ${requests.length}`)
          break
        }
        default:
          failures.push(`step ${i}: unknown step ${name}`)
      }
    } catch (error) {
      failures.push(`step ${i} (${name}): ${error.stack ?? error}`)
    }
  }

  const requests = await control("GET", "/_control/requests")
  const violations = await control("GET", "/_control/violations")

  for (const v of violations) failures.push(`violation in request ${v.request}: ${v.rule} — ${v.detail}`)

  const expected = scenario.expect?.requests
  if (expected) {
    const vars = {}
    const view = requests.map((r) => ({ compressed: r.compressed, count: r.events.length, events: r.events }))
    if (view.length !== expected.length) {
      failures.push(`expected ${expected.length} requests, got ${view.length}: ${summarise(view)}`)
    }
    expected.forEach((want, n) => {
      const got = view[n]
      if (!got) return
      const { same_messages_as: retryOf, ...rest } = want
      if (retryOf !== undefined) {
        const ids = (r) => (r?.events ?? []).map((e) => e.message_id).join(",")
        if (ids(got) !== ids(view[retryOf]))
          failures.push(`request ${n}: expected a retry of request ${retryOf} — the same message_ids, in order`)
      }
      failures.push(...matches(rest, got, `request ${n}`, vars, START))
    })
  }

  return failures
}

function summarise(requests) {
  return requests
    .map((r) => `[${r.events.map((e) => (e.type === "identify" ? `identify${e.user_id ? `(${e.user_id})` : ""}` : e.event)).join(", ")}]`)
    .join(" ")
}

async function main() {
  const filter = process.argv[2] ?? ""
  const { server } = createFakeServer()
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve))
  const endpoint = `http://127.0.0.1:${server.address().port}`

  const control = async (method, path, body) => {
    const response = await fetch(`${endpoint}${path}`, {
      method,
      headers: { "content-type": "application/json" },
      body: body ? JSON.stringify(body) : undefined,
    })
    return response.json()
  }

  const files = readdirSync(SCENARIOS).filter((f) => f.endsWith(".json") && f.includes(filter)).sort()
  let failed = 0

  for (const file of files) {
    const scenario = JSON.parse(readFileSync(join(SCENARIOS, file), "utf8"))
    const failures = await runScenario(scenario, endpoint, control)
    if (failures.length === 0) {
      console.log(`  ok   ${file}`)
    } else {
      failed++
      console.log(`  FAIL ${file} — ${scenario.title}`)
      for (const f of failures) console.log(`         ${f}`)
    }
  }

  server.close()
  console.log(`\n${files.length - failed}/${files.length} scenarios passed`)
  process.exit(failed === 0 ? 0 : 1)
}

main()
