// A reference implementation of the client contract — **for testing the conformance harness only.**
//
// It is not a Shonket SDK and is not published. It exists so that the scenarios and the fake server
// can be proved end to end before any real library does: when a real library fails a scenario,
// this passing it is how you know the scenario is right and the library is wrong.
//
// Time is driven by the test, not by timers: nothing happens until `tick()` is called, and `now()`
// comes from the clock it is given. Storage is a plain object the test keeps across a "restart".

import { gzipSync } from "node:zlib"
import { randomUUID } from "node:crypto"

const SESSION_GAP_MS = 30 * 60 * 1000
const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000
const MAX_EVENT_BYTES = 32 * 1024
const MAX_PER_REQUEST = 100
const BACKOFF_CAP_MS = 5 * 60 * 1000
const RETRY_AFTER_CAP_MS = 60 * 60 * 1000
const RECENT_OPENS = 50

export class SecretKeyError extends Error {
  constructor() {
    super("A secret key (sk_…) must never be put in an app. Create a publishable key (pk_live_…).")
    this.code = "secret_key"
  }
}

export class ReferenceClient {
  constructor({ apiKey, endpoint, clock, disk, device, flushAt = 20, flushInterval = 10, maxQueueSize = 10_000, requestTimeout = 30, log = () => {} }) {
    if (apiKey.startsWith("sk_")) throw new SecretKeyError()
    this.apiKey = apiKey
    this.endpoint = endpoint
    this.clock = clock
    this.disk = disk
    this.device = device
    this.flushAtCount = flushAt
    this.flushIntervalMs = flushInterval * 1000
    this.maxQueueSize = maxQueueSize
    this.requestTimeoutMs = requestTimeout * 1000
    this.log = log

    this.stopped = false // a 401 or 403, until the app restarts
    this.pausedUntil = 0 // a 402
    this.retryAt = 0
    this.attempt = 0
    this.batchLimit = MAX_PER_REQUEST
    this.lastFlushAt = clock.now()
  }

  // — lifecycle —

  /**
   * The process starting. A launch in the background — to deliver a push, a silent notification or a
   * background fetch — loads state and nothing more; the start proper happens when the app first
   * comes to the foreground.
   */
  async start({ inBackground = false } = {}) {
    const d = this.disk
    d.queue ??= []
    d.anonymousId ??= randomUUID()
    if (inBackground) {
      this.pendingStart = true
      return
    }
    return this.foregroundStart()
  }

  async foregroundStart() {
    const d = this.disk
    this.pendingStart = false
    // The 30-minute rule holds across the app being killed: a cold start after a long absence is a
    // new session, and the campaign that brought the person in last time is over.
    if (!d.sessionId) this.newSession()
    else this.endSessionIfAway()
    d.backgroundAt = null
    if (d.optedOut) return
    // At every start: tell the server what this device is now — signed in or out.
    this.enqueueIdentify()
    await this.flush()
  }

  background() {
    this.disk.backgroundAt = this.clock.now()
    return this.flush()
  }

  foreground() {
    if (this.pendingStart) return this.foregroundStart()
    this.endSessionIfAway()
    this.disk.backgroundAt = null
  }

  endSessionIfAway() {
    const away = this.disk.backgroundAt
    if (away != null && this.clock.now() - away >= SESSION_GAP_MS) {
      this.newSession()
      this.disk.campaignId = null
    }
  }

  newSession() {
    this.disk.sessionId = randomUUID()
  }

  // — the public API —

  track(event, properties = {}) {
    if (this.reserved(event)) return Promise.resolve()
    this.enqueue({ type: "track", event, properties })
    return this.maybeFlush()
  }

  screen(name, properties = {}) {
    if (this.reserved(name)) return Promise.resolve()
    this.enqueue({ type: "screen", event: name, properties })
    return this.maybeFlush()
  }

  reserved(name) {
    const text = String(name)
    if (text.startsWith("$")) {
      this.log(`dropped ${text}: names starting with $ are reserved for the library`)
      return true
    }
    if (graphemes(text) > 128) {
      this.log(`dropped an event whose name is over 128 characters`)
      return true
    }
    return false
  }

  async identify(userId, traits = {}, userHash) {
    const d = this.disk
    const id = String(userId)
    if ([...id].length > 255) {
      this.log("identify ignored: a user id is at most 255 characters")
      return
    }
    // Someone else, without a sign-out in between: sign the first person out properly.
    if (d.userId && d.userId !== id) await this.reset()
    if (d.userId !== id) d.userHash = null
    d.userId = id
    if (userHash) d.userHash = userHash
    this.enqueueIdentify(traits)
    await this.flush()
  }

  async reset() {
    await this.flush()
    const d = this.disk
    d.userId = null
    d.userHash = null
    d.campaignId = null
    d.anonymousId = randomUUID()
    this.newSession()
    this.enqueueIdentify()
    await this.flush()
  }

  async setPushToken(token) {
    if (token === this.disk.pushToken) return
    this.disk.pushToken = token
    this.enqueueIdentify()
    await this.flush()
  }

  /**
   * `data` is the notification's FCM data map — flat string keys and values — and `messageId` its
   * FCM message id, which the map does not carry.
   */
  async handleNotificationOpened(data = {}, messageId = null) {
    const d = this.disk
    // An open counts once, however many times the platform delivers it — a cold start and then
    // the activity being recreated, for instance. Remembered in the store, so across relaunches.
    d.recentOpens ??= []
    if (messageId && d.recentOpens.includes(messageId)) return data.deeplink ?? null
    if (messageId) d.recentOpens = [...d.recentOpens, messageId].slice(-RECENT_OPENS)

    if (data.campaign_id) {
      d.campaignId = data.campaign_id
      this.enqueue({ type: "track", event: "$notification_opened", properties: {} })
      await this.flush()
    }
    return data.deeplink ?? null
  }

  optOut() {
    this.disk.optedOut = true
    this.disk.queue = []
  }

  async optIn() {
    if (!this.disk.optedOut) return
    this.disk.optedOut = false
    this.enqueueIdentify()
    await this.flush()
  }

  // — the queue —

  context({ withToken = false } = {}) {
    const d = this.disk
    const context = {
      platform: this.device.platform,
      library: { name: "shonket-reference", version: "0.0.0" },
      app_version: this.device.appVersion,
      os_version: this.device.osVersion,
      device_model: this.device.model,
      locale: this.device.locale,
      timezone: this.device.timezone,
      session_id: d.sessionId,
    }
    if (d.campaignId) context.campaign_id = d.campaignId
    if (withToken && d.pushToken) context.push_token = d.pushToken
    return context
  }

  enqueueIdentify(traits = {}) {
    const event = { type: "identify", traits }
    this.enqueue(event, { withToken: true })
  }

  enqueue(fields, { withToken = false } = {}) {
    const d = this.disk
    if (d.optedOut) return

    // Stamped now — when the call happened — and kept with the event until it is confirmed.
    const event = {
      ...fields,
      message_id: randomUUID(),
      timestamp: new Date(this.clock.now()).toISOString(),
      anonymous_id: d.anonymousId,
      context: this.context({ withToken }),
    }
    if (d.userId) event.user_id = d.userId
    if (d.userId && d.userHash) event.user_hash = d.userHash
    if (event.type === "identify" && Object.keys(event.traits).length === 0) delete event.traits

    if (Buffer.byteLength(JSON.stringify(event)) > MAX_EVENT_BYTES) {
      this.log(`dropped ${event.event ?? event.type}: larger than 32 KB`)
      return
    }

    d.queue.push(event)
    while (d.queue.length > this.maxQueueSize) {
      d.queue.shift()
      d.dropped = (d.dropped ?? 0) + 1
    }
  }

  maybeFlush() {
    return this.disk.queue.length >= this.flushAtCount ? this.flush() : Promise.resolve()
  }

  /** Called by the test after moving the clock: does whatever is now due. */
  async tick() {
    const now = this.clock.now()
    if (this.disk.queue.length === 0) return
    if (this.retryAt && now >= this.retryAt) return this.flush()
    if (!this.retryAt && now - this.lastFlushAt >= this.flushIntervalMs) return this.flush()
  }

  // — sending —

  async flush() {
    if (this.flushing) return this.flushing
    this.flushing = this.drain().finally(() => (this.flushing = null))
    return this.flushing
  }

  async drain() {
    const d = this.disk
    while (d.queue.length > 0) {
      const now = this.clock.now()
      if (d.optedOut || this.stopped || now < this.pausedUntil || now < this.retryAt) return
      this.lastFlushAt = now

      // Too old to send usefully: see spec/decisions.md.
      d.queue = d.queue.filter((e) => now - Date.parse(e.timestamp) <= MAX_AGE_MS)
      if (d.queue.length === 0) return

      const batch = d.queue.slice(0, this.batchLimit)
      const outcome = await this.send(batch)
      // Removed by message_id, not by position: while the request was out the queue may have
      // changed — a full queue drops its oldest, which may be the very events being sent.
      const sent = new Set(batch.map((e) => e.message_id))
      if (outcome === "remove") {
        d.queue = d.queue.filter((e) => !sent.has(e.message_id))
        this.retryAt = 0
        this.attempt = 0
        this.batchLimit = MAX_PER_REQUEST
      } else if (outcome === "split") {
        if (batch.length === 1) d.queue = d.queue.filter((e) => !sent.has(e.message_id))
        else this.batchLimit = Math.max(1, Math.floor(batch.length / 2))
      } else {
        return
      }
    }
  }

  async send(batch) {
    const json = Buffer.from(JSON.stringify({ batch }))
    const compress = json.length > 1024
    const headers = {
      authorization: `Bearer ${this.apiKey}`,
      "content-type": "application/json",
      ...(compress ? { "content-encoding": "gzip" } : {}),
    }

    let response
    try {
      response = await fetch(`${this.endpoint}/v1/ingest`, {
        method: "POST",
        headers,
        body: compress ? gzipSync(json) : json,
        signal: AbortSignal.timeout(this.requestTimeoutMs),
        // A redirect is not Shonket answering; followed, a login page's 200 would delete the batch.
        redirect: "manual",
      })
    } catch {
      this.backoff()
      return "keep"
    }

    const body = await response.json().catch(() => ({}))
    const status = response.status

    if (status === 202 || status === 422) {
      for (const r of body.results ?? []) this.log(`event ${r.index}: ${JSON.stringify(r.errors ?? r.warnings)}`)
      return "remove"
    }
    if (status === 413) return "split"
    if (status === 401 || status === 403) {
      this.stopped = true
      this.log(`sending stopped: ${body.error?.code}`)
      return "keep"
    }
    if (status === 402) {
      this.pausedUntil = this.clock.now() + 60 * 60 * 1000
      return "keep"
    }
    if (status === 400 || status === 415) {
      // The request was wrong, and sending it again would get the same answer. A bug in the
      // library, so it is logged as one.
      this.log(`request refused (${status} ${body.error?.code}): this is a bug in the library`)
      return "remove"
    }
    if (status === 408 || status === 429 || status >= 500) {
      const retryAfter = Number(response.headers.get("retry-after"))
      this.backoff(Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter * 1000 : null)
      return "keep"
    }
    // Anything else — a 404, a redirect, a 200 — is not the server answering: a proxy, a wrong
    // endpoint, a deploy in progress. Keep the events and try again.
    this.log(`unexpected answer ${status} from ${this.endpoint}: keeping the batch`)
    this.backoff()
    return "keep"
  }

  backoff(retryAfterMs = null) {
    let wait
    if (retryAfterMs !== null) {
      // A minimum: plus up to 20% so phones told the same number spread out, and at most an hour.
      wait = Math.min(retryAfterMs, RETRY_AFTER_CAP_MS) * (1 + Math.random() * 0.2)
    } else {
      const base = Math.min(1000 * 2 ** this.attempt, BACKOFF_CAP_MS)
      wait = base * (1 + (Math.random() * 0.4 - 0.2))
    }
    this.attempt += 1
    this.retryAt = this.clock.now() + Math.round(wait)
  }
}

// User-perceived characters, as the server counts an event name: a Bengali conjunct or an emoji with
// modifiers is one.
function graphemes(text) {
  return [...new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text)].length
}
