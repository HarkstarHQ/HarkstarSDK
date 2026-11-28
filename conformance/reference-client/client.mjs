// A reference implementation of the client contract — **for testing the conformance harness only.**
//
// It is not a Harkstar SDK and is not published. It exists so that the scenarios and the fake server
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
  constructor({ apiKey, endpoint, clock, disk, device, flushAt = 20, flushInterval = 10, maxQueueSize = 10_000, requestTimeout = 30, startOptedOut = false, log = () => {} }) {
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
    this.startOptedOut = startOptedOut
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
    // Opted out, nothing is queued — including what an app that has just switched startOptedOut on
    // had queued before.
    if (this.optedOut) d.queue = []
    // Sending, the start's identify does an unlink's work: only an app that switched startOptedOut
    // off for people who never chose gets here with one held.
    else d.pendingUnlink = null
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
    // Opted out, an unlink still held is the one thing sent.
    if (this.optedOut) return d.pendingUnlink ? this.flush() : undefined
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

  // A notification opened after 30 minutes or more in the background starts the new session — the
  // person is back, whether or not the platform has said so yet. A tap can be reported before the
  // app counts as in the foreground (on Android it is), and rolled over only then, the session
  // would end just after the open and take its campaign with it.
  rollSessionIfAway() {
    const d = this.disk
    const now = this.clock.now()
    if (d.backgroundAt != null && now - d.backgroundAt >= SESSION_GAP_MS) {
      this.newSession()
      d.campaignId = null
      d.backgroundAt = now
    }
  }

  // An event made after 30 minutes or more in the background, with the app still there — a
  // background task's — no longer carries the campaign: its session is over. It starts no session
  // of its own, since nobody is using the app.
  endCampaignIfAway() {
    const d = this.disk
    if (d.backgroundAt != null && this.clock.now() - d.backgroundAt >= SESSION_GAP_MS) d.campaignId = null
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
    const someoneElse = d.userId && d.userId !== id
    if (someoneElse) this.signOut()
    if (d.userId !== id) d.userHash = null
    d.userId = id
    if (userHash) d.userHash = userHash
    const identified = this.enqueueIdentify(traits)
    // This person's events start a request of their own, after the sign-out's.
    if (someoneElse) this.startsRequest(identified)
    await this.flush()
  }

  async reset() {
    this.signOut()
    await this.flush()
  }

  // A signed-out identify carrying nothing but the push token and the library: it moves the token
  // off the previous person's device on the server.
  unlinkEvent(anonymousId, token, timestamp = new Date(this.clock.now()).toISOString()) {
    return {
      type: "identify",
      message_id: randomUUID(),
      timestamp,
      anonymous_id: anonymousId,
      context: { library: { name: "harkstar-reference", version: "0.0.0" }, push_token: token },
    }
  }

  // Contract §9's steps 2–4, all at once, before anything is awaited: an app that calls track()
  // just after reset() without awaiting it must not have that event sent as the person who left.
  // Step 1 is the flush that follows: their queued events keep their ids, so sending them
  // afterwards changes nothing about whose they are, and the sign-out's identify is marked to
  // start a request of its own — so whichever flush sends them, this one or one already under
  // way, they go in requests of their own.
  //
  // If the server may have this device linked to the person leaving, the sign-out must reach it
  // (contract §10). Sending, its identify is remembered, so that an optOut() discarding it
  // undelivered keeps an unlink in its place. Opted out, nothing is queued; with a push token known,
  // an unlink is held instead — the only thing sent while opted out.
  signOut() {
    const d = this.disk
    const linked = d.linked || d.pendingUnlink || d.queue.some((e) => e.message_id === d.queuedSignOut)
    const out = this.optedOut
    d.userId = null
    d.userHash = null
    d.campaignId = null
    d.anonymousId = randomUUID()
    this.newSession()
    const signedOut = this.enqueueIdentify()
    this.startsRequest(signedOut)
    d.linked = false
    d.queuedSignOut = linked && !out ? signedOut : null
    d.pendingUnlink = linked && out && d.pushToken ? this.unlinkEvent(d.anonymousId, d.pushToken) : null
  }

  // No request will hold this event together with any before it.
  startsRequest(messageId) {
    if (!messageId) return
    this.disk.requestStarts = [...(this.disk.requestStarts ?? []), messageId]
  }

  async setPushToken(token) {
    if (token === this.disk.pushToken) return
    this.disk.pushToken = token
    this.enqueueIdentify()
    await this.flush()
  }

  /**
   * Firebase has registered the app by its installation id: reported like a token, and also when
   * unchanged — once a process (contract §9). A client object is one process.
   */
  async installationIdRegistered(id) {
    if (id === this.disk.pushToken && this.reportedRegistration) return
    this.reportedRegistration = true
    this.disk.pushToken = id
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

    // Someone opened a notification: whatever it was, they are back.
    this.rollSessionIfAway()
    if (data.campaign_id) {
      d.campaignId = data.campaign_id
      this.enqueue({ type: "track", event: "$notification_opened", properties: {} })
      await this.flush()
    }
    return data.deeplink ?? null
  }

  // The person's choice is recorded — `optedOut` or `optedIn` — and wins over `startOptedOut`, which
  // only says what to do until there is one.
  get optedOut() {
    const d = this.disk
    return Boolean(d.optedOut) || (this.startOptedOut && !d.optedIn)
  }

  // A sign-out still queued, from a device the server may have as the person's, is not lost with the
  // queue: an unlink under its anonymous id, with its token and time, is held in its place.
  optOut() {
    const d = this.disk
    const signOut = d.queue.find((e) => e.message_id === d.queuedSignOut)
    if (signOut?.context.push_token)
      d.pendingUnlink = this.unlinkEvent(signOut.anonymous_id, signOut.context.push_token, signOut.timestamp)
    d.queuedSignOut = null
    d.optedOut = true
    d.optedIn = false
    d.queue = []
  }

  async optIn() {
    const wasOut = this.optedOut
    this.disk.optedOut = false
    this.disk.optedIn = true
    // The identify sent now is under the same anonymous id, with the token: it supersedes an unlink.
    this.disk.pendingUnlink = null
    if (!wasOut) return
    this.enqueueIdentify()
    await this.flush()
  }

  // — the queue —

  context({ withToken = false } = {}) {
    const d = this.disk
    const context = {
      platform: this.device.platform,
      library: { name: "harkstar-reference", version: "0.0.0" },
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

  // Returns the identify's message id, if it was queued.
  enqueueIdentify(traits = {}) {
    const event = { type: "identify", traits }
    const id = this.enqueue(event, { withToken: true })
    // The server may now have this device linked to someone: a reset while opted out unlinks it.
    if (id && this.disk.userId) this.disk.linked = true
    return id
  }

  // Returns the event's message id, if it was queued.
  enqueue(fields, { withToken = false } = {}) {
    const d = this.disk
    if (this.optedOut) return null
    this.endCampaignIfAway()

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
      return null
    }

    d.queue.push(event)
    while (d.queue.length > this.maxQueueSize) {
      d.queue.shift()
      d.dropped = (d.dropped ?? 0) + 1
    }
    return event.message_id
  }

  maybeFlush() {
    return this.disk.queue.length >= this.flushAtCount ? this.flush() : Promise.resolve()
  }

  /** Called by the test after moving the clock: does whatever is now due. */
  async tick() {
    const now = this.clock.now()
    if (this.optedOut ? !this.disk.pendingUnlink : this.disk.queue.length === 0) return
    if (this.retryAt && now >= this.retryAt) return this.flush()
    if (!this.retryAt && now - this.lastFlushAt >= this.flushIntervalMs) return this.flush()
  }

  // — sending —

  async flush() {
    if (this.flushing) return this.flushing
    this.flushing = this.drain().finally(() => (this.flushing = null))
    return this.flushing
  }

  // The oldest events, up to the batch limit — stopping short of an event marked to start a
  // request of its own (a sign-out's identify, and the next person's).
  nextBatch() {
    const d = this.disk
    const queued = new Set(d.queue.map((e) => e.message_id))
    d.requestStarts = (d.requestStarts ?? []).filter((id) => queued.has(id))
    const starts = new Set(d.requestStarts)
    const batch = []
    for (const event of d.queue) {
      if (batch.length === this.batchLimit) break
      if (batch.length > 0 && starts.has(event.message_id)) break
      batch.push(event)
    }
    return batch
  }

  async drain() {
    const d = this.disk
    if (this.optedOut) return this.drainUnlink()
    while (d.queue.length > 0) {
      const now = this.clock.now()
      if (this.optedOut || this.stopped || now < this.pausedUntil || now < this.retryAt) return
      this.lastFlushAt = now

      // Too old to send usefully: see spec/decisions.md.
      d.queue = d.queue.filter((e) => now - Date.parse(e.timestamp) <= MAX_AGE_MS)
      if (d.queue.length === 0) return

      const batch = this.nextBatch()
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

  // Opted out, the one thing sent is a held unlink, on its own.
  async drainUnlink() {
    const d = this.disk
    const unlink = d.pendingUnlink
    const now = this.clock.now()
    if (!unlink || this.stopped || now < this.pausedUntil || now < this.retryAt) return
    this.lastFlushAt = now
    const outcome = await this.send([unlink])
    if (outcome === "keep") return
    if (outcome === "remove") {
      this.retryAt = 0
      this.attempt = 0
    }
    // Only if it is still the one held: a reset or optIn while it was out replaced it.
    if (d.pendingUnlink?.message_id === unlink.message_id) d.pendingUnlink = null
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
        // A redirect is not Harkstar answering; followed, a login page's 200 would delete the batch.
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
