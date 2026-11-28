// A fake Harkstar ingest server for testing client libraries.
//
// It answers `POST /v1/ingest` the way the real server does — or the way a scenario tells it to —
// and checks every request against the client contract (spec/contract.md), recording anything a
// library got wrong as a *violation*. A scenario passes only if there are none.
//
// No dependencies beyond Node itself, so it runs unchanged on every CI runner.
//
//   node conformance/server/server.mjs [--port 4747] [--host 0.0.0.0]
//
// An Android emulator reaches the host machine at 10.0.2.2; an iOS simulator at localhost.
//
// Control endpoints, for a test driver:
//   POST /_control/scenario   {"responses": [...], "identity_verification": false}
//   GET  /_control/requests   every ingest request received, decoded
//   GET  /_control/violations every contract violation seen
//   POST /_control/reset      forget everything

import { createServer } from "node:http"
import { gunzipSync } from "node:zlib"
import { createHmac } from "node:crypto"
import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const here = dirname(fileURLToPath(import.meta.url))
const FIXTURES = join(here, "..", "fixtures")

/** The identity verification secret the fake server checks `user_hash` against. */
export const TEST_IDENTITY_SECRET = "0".repeat(64)

export function userHash(userId, secret = TEST_IDENTITY_SECRET) {
  return createHmac("sha256", secret).update(String(userId)).digest("hex")
}

const MAX_BATCH = 100
const MAX_BODY = 4_000_000
const MAX_EVENT_BYTES = 32 * 1024
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const ISO_WITH_OFFSET = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/
const TYPES = ["track", "screen", "identify"]
const CAMEL = ["userId", "anonymousId", "messageId", "previousId", "userHash", "pushToken"]
const CONTEXT_KEYS = [
  "platform",
  "library",
  "app_version",
  "os_version",
  "device_model",
  "locale",
  "timezone",
  "session_id",
  "campaign_id",
  "push_token",
]

function graphemes(text) {
  return [...new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text)].length
}

// As the real server reads it: `gzip` or `x-gzip`, in any case.
function isGzip(headers) {
  return ["gzip", "x-gzip"].includes(String(headers["content-encoding"] ?? "").trim().toLowerCase())
}

function fixture(name) {
  return JSON.parse(readFileSync(join(FIXTURES, `${name}.json`), "utf8"))
}

export function createFakeServer() {
  const state = { responses: [], verification: false, requests: [], violations: [], seen: new Set() }

  function violate(request, rule, detail) {
    state.violations.push({ request, rule, detail })
  }

  // The contract, checked on every request. Each failure names the rule in spec/contract.md.
  function check(index, headers, raw, events) {
    const auth = headers["authorization"] ?? ""
    if (!/^Bearer pk_live_/.test(auth))
      violate(index, "§2 publishable key", `Authorization was ${JSON.stringify(auth.slice(0, 16))}`)
    if (!(headers["content-type"] ?? "").startsWith("application/json"))
      violate(index, "§4 content type", headers["content-type"])
    if (raw.length > 1024 && !isGzip(headers))
      violate(index, "§4.4 gzip", `${raw.length} bytes sent uncompressed`)
    if (events.length > MAX_BATCH)
      violate(index, "§4 batch size", `${events.length} events in one request`)
    if (raw.length > MAX_BODY) violate(index, "§4 body size", `${raw.length} bytes`)

    events.forEach((event, i) => {
      const at = `${index}.${i}`
      for (const key of CAMEL)
        if (key in event) violate(at, "§4 snake_case", `field ${key}`)
      if (!TYPES.includes(event.type)) violate(at, "§4 type", JSON.stringify(event.type))
      if (event.type !== "identify" && (typeof event.event !== "string" || !event.event))
        violate(at, "§4 event name", "missing")
      if (["$identify", "$alias"].includes(event.event))
        violate(at, "§4 reserved names", event.event)
      if (typeof event.event === "string" && event.event.startsWith("$") && event.event !== "$notification_opened")
        violate(at, "§3 reserved names", `${event.event} sent from the app`)
      // Counted as the server counts them: names in user-perceived characters, ids in code points.
      if (typeof event.event === "string" && graphemes(event.event) > 128)
        violate(at, "§4 event name", `${graphemes(event.event)} characters`)
      for (const id of ["anonymous_id", "user_id"])
        if (typeof event[id] === "string" && [...event[id]].length > 255)
          violate(at, `§4 ${id}`, `${[...event[id]].length} characters`)
      if (event.traits !== undefined && event.type !== "identify")
        violate(at, "§4 traits", `on a ${event.type}`)
      if (!UUID.test(event.message_id ?? "")) violate(at, "§5 message_id", event.message_id)
      if (!ISO_WITH_OFFSET.test(event.timestamp ?? ""))
        violate(at, "§4 timestamp", event.timestamp)
      if (typeof event.anonymous_id !== "string" || !event.anonymous_id)
        violate(at, "§7 anonymous_id", "missing")
      if (Buffer.byteLength(JSON.stringify(event)) > MAX_EVENT_BYTES)
        violate(at, "§4 event size", "over 32 KB")
      if (event.user_hash !== undefined && event.user_id === undefined)
        violate(at, "§7 user_hash", "without user_id")

      const context = event.context ?? {}
      for (const key of Object.keys(context))
        if (!CONTEXT_KEYS.includes(key)) violate(at, "§4.3 context keys", key)
      if ("push_token" in context && event.type !== "identify")
        violate(at, "§4.3 push_token", `on a ${event.type}`)
      // The one event without a platform or a session: the unlink a reset() while opted out sends —
      // a signed-out identify carrying nothing but the library and the push token (§10).
      const unlink =
        event.type === "identify" &&
        event.user_id === undefined &&
        event.traits === undefined &&
        typeof context.push_token === "string" &&
        Object.keys(context).every((key) => ["library", "push_token"].includes(key))
      if (!unlink && (typeof context.platform !== "string" || !["ios", "android", "web"].includes(context.platform)))
        violate(at, "§4.3 platform", JSON.stringify(context.platform))
      if (context.timezone !== undefined && /^[+-]|^(GMT|UTC)[+-]/.test(context.timezone))
        violate(at, "§4.3 timezone", context.timezone)
      if (!unlink && (typeof context.session_id !== "string" || !context.session_id))
        violate(at, "§6 session_id", "missing")
    })
  }

  // What the real server would answer, when the scenario does not script it: accepted, with
  // duplicates counted by message_id the way the real server deduplicates them.
  function accept(events) {
    const results = []
    let accepted = 0
    let duplicates = 0
    let rejected = 0

    events.forEach((event, index) => {
      const given = typeof event.user_hash === "string" ? event.user_hash.toLowerCase() : null
      if (state.verification && event.user_id !== undefined && given !== userHash(event.user_id)) {
        rejected++
        // The real server's wording, from the recorded answer.
        results.push({ index, status: "rejected", errors: fixture("user_hash_rejected").results[0].errors })
      } else if (state.seen.has(event.message_id)) {
        duplicates++
      } else {
        state.seen.add(event.message_id)
        accepted++
      }
    })

    if (accepted === 0 && rejected > 0)
      return { status: 422, body: { accepted, rejected, duplicates, sampled_out: 0, results } }
    return { status: 202, body: { accepted, rejected, duplicates, sampled_out: 0, results } }
  }

  function scripted() {
    const next = state.responses.shift()
    if (!next || next === "accept") return null
    // The connection closes with no answer — what a dropped network looks like to the library.
    if (next === "drop") return { drop: true }
    const body = typeof next.body === "string" && next.body.startsWith("fixture:")
      ? fixture(next.body.slice("fixture:".length))
      : next.body ?? {}
    return { status: next.status, headers: next.headers ?? {}, body }
  }

  async function handleIngest(req, res) {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    let raw = Buffer.concat(chunks)
    const index = state.requests.length
    const compressed = isGzip(req.headers)
    const unreadable = (rule, detail, status, answer) => {
      state.requests.push({ index, at: Date.now(), headers: req.headers, compressed, events: [], unreadable: true })
      violate(index, rule, detail)
      return send(res, status, fixture(answer))
    }

    // The real server's answers, in the real server's order: the encoding, then the gzip, then the JSON.
    const encoding = String(req.headers["content-encoding"] ?? "").trim().toLowerCase()
    if (encoding && encoding !== "identity" && !compressed)
      return unreadable("§4.4 encoding", encoding, 415, "unsupported_content_encoding")

    if (compressed) {
      try {
        raw = gunzipSync(raw)
      } catch {
        return unreadable("§4.4 gzip", "declared gzip, but not gzip", 400, "malformed_gzip")
      }
    }

    let body
    try {
      body = JSON.parse(raw.toString("utf8"))
    } catch {
      return unreadable("§4 body", "not JSON", 400, "malformed_json")
    }

    const events = Array.isArray(body?.batch) ? body.batch : []
    if (!Array.isArray(body?.batch)) violate(index, "§4 envelope", "no batch array")

    state.requests.push({ index, at: Date.now(), headers: req.headers, compressed, events })
    check(index, req.headers, raw, events)

    const reply = scripted()
    if (reply?.drop) return req.socket.destroy()
    if (reply) {
      // A scripted 202 still has to count what it accepted, or a later retry would look fresh.
      if (reply.status === 202) events.forEach((e) => state.seen.add(e.message_id))
      return send(res, reply.status, reply.body, reply.headers)
    }

    const { status, body: answer } = accept(events)
    return send(res, status, answer)
  }

  function send(res, status, body, headers = {}) {
    res.writeHead(status, { "content-type": "application/json", ...headers })
    res.end(JSON.stringify(body))
  }

  async function json(req) {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    return chunks.length ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : {}
  }

  const server = createServer(async (req, res) => {
    try {
      if (req.method === "POST" && req.url === "/v1/ingest") return await handleIngest(req, res)
      if (req.method === "POST" && req.url === "/_control/scenario") {
        const scenario = await json(req)
        state.responses = [...(scenario.responses ?? [])]
        state.verification = scenario.identity_verification === true
        return send(res, 200, { ok: true })
      }
      if (req.method === "GET" && req.url === "/_control/requests") return send(res, 200, state.requests)
      if (req.method === "GET" && req.url === "/_control/violations") return send(res, 200, state.violations)
      if (req.method === "POST" && req.url === "/_control/reset") {
        Object.assign(state, { responses: [], verification: false, requests: [], violations: [], seen: new Set() })
        return send(res, 200, { ok: true })
      }
      send(res, 404, { error: { code: "not_found", message: "Not Found", details: {} } })
    } catch (error) {
      send(res, 500, { error: { code: "internal_error", message: String(error), details: {} } })
    }
  })

  return { server, state }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const arg = (name, fallback) => {
    const i = process.argv.indexOf(`--${name}`)
    return i > -1 ? process.argv[i + 1] : fallback
  }
  const port = Number(arg("port", process.env.PORT ?? 4747))
  const host = arg("host", "0.0.0.0")
  const { server } = createFakeServer()
  // The port actually bound — with --port 0 the system picks one, and a driver reads it from here.
  server.listen(port, host, () => console.log(`fake Harkstar ingest on http://${host}:${server.address().port}`))
}
