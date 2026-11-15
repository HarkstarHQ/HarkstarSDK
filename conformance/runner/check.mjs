// Checks what a library sent against a scenario's expectations — the one place that is done.
//
// Every library's driver runs a scenario's steps in its own language, then hands what the fake
// server received to this, rather than re-implementing the matching. Used by run.mjs, and from the
// command line by drivers in other languages:
//
//   node conformance/runner/check.mjs < input.json
//
// where input.json is {"scenario": {...}, "requests": [...], "violations": [...]} — the last two as
// the fake server's /_control/requests and /_control/violations return them. Prints a JSON array of
// failure messages; empty means the scenario passed. Exits 0 either way: the driver decides.

import { fileURLToPath } from "node:url"
import { matches } from "./match.mjs"

/** When every scenario starts, on the library's clock. */
export const START = Date.parse("2026-11-10T08:00:00.000Z")

export function check(scenario, requests, violations) {
  const failures = []
  for (const v of violations) failures.push(`violation in request ${v.request}: ${v.rule} — ${v.detail}`)

  const expected = scenario.expect?.requests
  if (!expected) return failures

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
  return failures
}

function summarise(requests) {
  return requests
    .map((r) => `[${r.events.map((e) => (e.type === "identify" ? `identify${e.user_id ? `(${e.user_id})` : ""}` : e.event)).join(", ")}]`)
    .join(" ")
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const chunks = []
  for await (const chunk of process.stdin) chunks.push(chunk)
  const { scenario, requests, violations } = JSON.parse(Buffer.concat(chunks).toString("utf8"))
  process.stdout.write(JSON.stringify(check(scenario, requests, violations ?? [])))
}
