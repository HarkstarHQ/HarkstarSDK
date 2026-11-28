# Conformance

Every Harkstar client library is tested against the same scenarios, the same fake server and the
same answers the real server gives. A library that passes them all behaves the way
[the contract](../spec/contract.md) says.

```
conformance/
  server/            the fake ingest server — zero dependencies, Node 20+
  scenarios/         one JSON file per rule: what the app does, what the server answers, what must be sent
  fixtures/          the real server's answers, recorded from it — never written by hand
  runner/            runs the scenarios against the reference client
  reference-client/  a test-only implementation of the contract that passes every scenario
```

Run them:

```
node conformance/runner/run.mjs            # all scenarios
node conformance/runner/run.mjs reset      # those whose file name contains "reset"
```

## Checking a scenario

A library's driver runs a scenario's steps in its own language, then hands what the fake server
received to `runner/check.mjs` — the one place expectations are checked, so no driver re-implements
the matching:

```
node conformance/runner/check.mjs < input.json   # {"scenario", "requests", "violations"} → failures as a JSON array
```

`requests` and `violations` are what `/_control/requests` and `/_control/violations` return. An empty
array means the scenario passed. The Kotlin driver is `kotlin/harkstar/src/jvmTest/.../ConformanceTest.kt`.

Start the fake server with `--port 0` to have the system pick a free port; it prints the address it
bound.

## The fake server

```
node conformance/server/server.mjs --port 4747
```

It listens on every interface. An iOS simulator reaches it at `localhost:4747`. An Android emulator
reaches it at `localhost:4747` too after `adb reverse tcp:4747 tcp:4747`; the host's `10.0.2.2` does
not work from an app targeting Android 17, which blocks local-network connections without a
permission.

It answers `POST /v1/ingest` as a scenario scripts it, or — when unscripted — as the real server
would, counting duplicates by `message_id`. Every request is checked against the contract, and
anything wrong is recorded as a **violation** naming the rule: a camelCase field, a missing
`message_id`, more than 100 events in a request, a push token on a `track`, an uncompressed body
over 1 KB, an event without a `platform` or `session_id` — but for the unlink a `reset()` while
opted out sends, a signed-out identify carrying only `library` and `push_token`. A scenario fails if
there is any violation.

Control endpoints, for a test driver:

| Endpoint | Does |
|---|---|
| `POST /_control/reset` | Forgets everything. Call before each scenario. |
| `POST /_control/scenario` | Takes the scenario's `server` object: scripted `responses` and whether `identity_verification` is on. |
| `GET /_control/requests` | Every ingest request received, decoded: `{ compressed, headers, events }`. |
| `GET /_control/violations` | Every contract violation seen. |

With `identity_verification` on, the server accepts `user_hash` only if it is the HMAC of the
`user_id` under the test secret `"0" × 64`.

## A scenario

```jsonc
{
  "title": "A 429 waits as long as Retry-After says",
  "config": { "flushAt": 20 },                       // overrides the library's defaults
  "server": {
    "responses": ["accept", { "status": 429, "headers": { "retry-after": "30" }, "body": "fixture:rate_limited" }]
  },
  "steps": [ { "start": {} }, { "track": { "event": "a" } }, { "flush": {} }, { "advance": 30 } ],
  "expect": { "requests": [ { "count": 1 }, { "events": [ { "event": "a" } ] }, { "same_messages_as": 1 } ] }
}
```

`config` takes the contract's settings (§2) by name — `flushAt`, `flushInterval`, `maxQueueSize`,
`startOptedOut` — and a `start`, `restart` or `launch_in_background` step may override them for that
launch, as an app update would.

`responses` are used in order, one per request; `"accept"` — or running out — means answer as the
real server would. `"drop"` closes the connection with no answer. `"fixture:name"` is a body from
`fixtures/`.

### Steps

A driver maps each step to its library's public API, in order:

| Step | Driver does |
|---|---|
| `start` | Creates the library with the scenario's config (plus any overrides in the step) and starts it. With `expect_error`, starting must fail with that reason. |
| `restart` | Throws the library away and creates a new one **on the same storage** — as if the app were killed and relaunched into the foreground — with any config overrides the step gives. |
| `launch_in_background` | The same, but the process started in the background — to deliver a push, a silent notification, a background fetch. Not a start until a `foreground` step. |
| `track`, `screen` | `track(event, properties)`, `screen(name, properties)`. |
| `track_many` | `count` tracks named `event`, each with `properties.n` = 0, 1, 2… |
| `identify` | `identify(user_id, traits, user_hash)`. `"user_hash": "valid"` means the HMAC of the user id under the test secret. |
| `reset`, `flush`, `opt_out`, `opt_in` | The call of that name. |
| `set_push_token` | `setPushToken(token)`. |
| `notification_opened` | `handleNotificationOpened(data, messageId)`, with the step's `data` (the FCM data map) and `message_id`. |
| `background`, `foreground` | The app going to the background or coming back. |
| `advance` | Moves the library's clock forward N seconds, **one second at a time**, letting anything due run. |
| `expect_request_within` | Moves the clock forward one second at a time, up to N, until the next request arrives; fails if none does. How a retry whose wait has jitter is asserted. |
| `assert_requests` | Fails unless exactly N requests have reached the server so far. |

So a driver needs three test hooks in its library: a **clock** it controls, **storage** it can keep
across a `restart`, and the **endpoint** pointed at the fake server. Scenarios start at
`2026-11-10T08:00:00.000Z` on that clock.

The device a driver reports is fixed, so expectations can name it: app version `3.1.0`, OS version
`18.1`, model `iPhone16,2`, locale `bn-BD`, timezone `Asia/Dhaka`, and whichever platform the library
runs on.

Two rules are not exercised here, and each library tests its own: the request timeout (§5) — the
clock is virtual, and a timeout is real time — and removing confirmed events by `message_id` while
the queue changes under an in-flight request, which needs the library's own concurrency.

### Expectations

`expect.requests` lists every request the server must have received, in order. Each is a partial
match — keys left out are not checked. Patterns:

| Pattern | Matches |
|---|---|
| `"<any>"` | any value |
| `"<platform>"` | `ios`, `android` or `web` — scenarios never assume which library is under test |
| `"<absent>"` | the key must not be there |
| `"<uuid>"`, `"<iso>"` | a UUID; an ISO-8601 time with an offset |
| `"<at:+N>"` | the scenario's start time plus N seconds |
| `"<capture:x>"`, `"<eq:x>"`, `"<ne:x>"` | remember a value; require the same one later; require a different one |
| `"<...>"` as the last array item | anything may follow |

On a request, `count` is its number of events, `compressed` whether it was gzip, and
`"same_messages_as": N` that it carries exactly the `message_id`s of request N — a retry.

## The fixtures

Recorded from the real ingest endpoint, in the states that produce each answer — a revoked key, a
suspended project, a full quota, a rate limit, ingest switched off. `index.json` has each one's
status and `Retry-After`. They are refreshed from the server's repository; they are never edited by
hand.

## The reference client

`reference-client/` is a small implementation of the contract used only to prove the scenarios and
the fake server. It is not an SDK and is not published. If a real library fails a scenario the
reference client passes, the library is wrong; if a scenario changes, the reference client changes
with it.
