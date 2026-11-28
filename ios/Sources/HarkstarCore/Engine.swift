import Foundation

/// The library's settings — contract §2.
package struct Configuration: Sendable {
    package var apiKey: String
    package var endpoint: String = "https://ingest.harkstar.com"
    package var flushAt: Int = 20
    package var flushIntervalSeconds: Int = 10
    package var maxQueueSize: Int = 10000
    package var requestTimeoutSeconds: Int = 30
    /// Until the person has made a choice — `optIn()` or `optOut()` — behave as opted out: nothing is
    /// queued or sent, not even the start's identify (contract §10).
    package var startOptedOut: Bool = false

    package init(apiKey: String, endpoint: String = "https://ingest.harkstar.com", flushAt: Int = 20,
                 flushIntervalSeconds: Int = 10, maxQueueSize: Int = 10000, requestTimeoutSeconds: Int = 30,
                 startOptedOut: Bool = false) {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.flushAt = flushAt
        self.flushIntervalSeconds = flushIntervalSeconds
        self.maxQueueSize = maxQueueSize
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.startOptedOut = startOptedOut
    }
}

/// A secret key in an app can be read by anyone who unpacks it — contract §2.
package struct SecretKeyError: Error, CustomStringConvertible {
    package init() {}
    package var description: String {
        "A secret key (sk_…) must never be put in an app: anyone can read it out. " +
            "Create a publishable key (pk_live_…) under API keys in the Harkstar dashboard."
    }
}

/// The client contract (`spec/contract.md`), independent of any platform — the Kotlin library's
/// `Engine`, in Swift.
///
/// Everything that happens is driven from outside: calls from the app, the app going to the
/// background and coming back, and `tick()` — which a platform calls every second, and the
/// conformance driver calls as it moves its clock. Nothing here sleeps or starts a timer, which is
/// what lets the scenarios run a week of retries in a second.
///
/// **Calls and sending are separate.** Each call makes all its changes — reads, decides and writes —
/// at once, under one lock, and returns whether a flush is due; sending is `flush()`, which waits on
/// the network. So a call made after another always sees that one's changes, even while its flush is
/// still waiting: a `track` after `reset()` can never go out under the person who just signed out.
/// (Kotlin gets the same order from coroutines that run until they first suspend; Swift has no such
/// start, so the split is made explicit.) For the same reason a confirmed batch is removed by
/// `message_id`, not by position.
///
/// The platform makes the calls in the order the app made them — the iOS facade, from one serial
/// queue — passing the time each was made as `at`. Calls and flushes may run on any thread: the
/// state is behind a lock, and one flush runs at a time.
///
/// Nothing here throws to the app for an ordinary failure — a full disk, a corrupt store, a network
/// error: each is logged, and the library carries on.
package final class Engine: @unchecked Sendable {
    private static let sessionGapMs: Int64 = 30 * 60 * 1000
    private static let maxAgeMs: Int64 = 7 * 24 * 60 * 60 * 1000
    private static let maxEventBytes = 32 * 1024
    private static let maxPerRequest = 100
    private static let compressOverBytes = 1024
    private static let backoffCapMs = 5.0 * 60 * 1000
    private static let retryAfterCapMs: Int64 = 60 * 60 * 1000
    private static let quotaPauseMs: Int64 = 60 * 60 * 1000
    private static let recentOpens = 50
    private static let maxName = 128
    private static let maxId = 255
    /// The longest a setting in seconds is taken as — a day — so no setting can overflow a sum.
    private static let maxSettingSeconds = 86400

    private let config: Configuration
    private let device: Device
    private let library: LibraryInfo
    private let transport: Transport
    private let storage: Storage
    private let clock: Clock
    private let ids: Ids
    private let random: Randomness
    private let log: Log

    /// Guards everything below: held briefly, never across a request.
    private let stateLock = NSLock()
    /// One flush at a time.
    private let flushLock = AsyncMutex()

    private var state: State
    /// What is queued: in memory, and on disk as a log (see `QueueLog`).
    private let queue: QueueLog
    /// The state as last saved, so an unchanged state is not written again.
    private var savedState: String?
    /// The next event queued starts a request of its own. Set at start when the state marks an event
    /// that never reached the log — a sign-out's identify, lost with a process killed between the two
    /// files — so that what the leaving person did still goes in requests of its own (contract §9).
    private var nextStartsRequest = false
    /// Events dropped from a full queue, for this run of the app: not saved, or a phone offline for
    /// days would rewrite the state with every event.
    private var dropped: Int64 = 0

    // For this run of the app only: a restart clears them (contract §5, decisions).
    private var stopped = false
    private var pausedUntil: Int64 = 0
    private var retryAt: Int64 = 0
    private var attempt = 0
    private var batchLimit = Engine.maxPerRequest
    private var lastFlushAt: Int64
    private var pendingStart = false
    /// Whether this process has reported an installation id since Firebase registered the app by it.
    private var reportedRegistration = false
    /// Whether the last save failed, so a full disk is reported once rather than on every call.
    private var saveFailing = false

    package init(config: Configuration, device: Device, library: LibraryInfo, transport: Transport,
                 storage: Storage, clock: Clock, ids: Ids, random: Randomness, log: Log) throws {
        if config.apiKey.trimmingCharacters(in: .whitespaces).hasPrefix("sk_") { throw SecretKeyError() }
        self.config = config
        self.device = device
        self.library = library
        self.transport = transport
        self.storage = storage
        self.clock = clock
        self.ids = ids
        self.random = random
        self.log = log
        var state = try Engine.load(storage, log) ?? State(anonymousId: ids.uuid())
        let queue = QueueLog(storage: storage, log: log)
        try queue.load()
        // Opted out, the queue is empty: a clear the last run could not save is made now — or what was
        // queued before an app switched startOptedOut on, with no choice made yet.
        if Engine.optedOut(state, config), !queue.isEmpty { queue.clear() }
        // Sending, nothing is held back for an unlink: the start's identify does its work. Only an app
        // that switched startOptedOut off for people who never chose gets here with one.
        if !Engine.optedOut(state, config) { state.pendingUnlink = nil }
        queue.commit()
        var startsRequest = false
        if state.requestStarts.contains(where: { !queue.contains($0) }) {
            startsRequest = true
            state.requestStarts = state.requestStarts.filter { queue.contains($0) }
        }
        self.state = state
        self.queue = queue
        nextStartsRequest = startsRequest
        lastFlushAt = clock.nowMillis()
    }

    private static func load(_ storage: Storage, _ log: Log) throws -> State? {
        let text: String?
        do {
            text = try storage.loadState()
        } catch let error as StorageUnavailable {
            // Not damaged, only unreadable for now: starting afresh would later overwrite the person.
            throw error
        } catch {
            log.warn("could not read the library's store, starting afresh: \(error)")
            return nil
        }
        guard let text, let data = text.data(using: .utf8) else { return nil }
        do {
            return try JSONDecoder().decode(State.self, from: data)
        } catch {
            // A new anonymous id, signed out, nothing queued: the device is new to the server.
            log.warn("the library's store could not be read, starting afresh: \(error)")
            return nil
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    // — lifecycle —

    /// The process starting. A launch in the background — to deliver a push, a silent notification or
    /// a background fetch — loads state and nothing more; the start proper happens when the app first
    /// comes to the foreground (contract §7). Returns whether to flush.
    package func start(inBackground: Bool = false) -> Bool {
        if inBackground {
            locked { pendingStart = true }
            return false
        }
        return locked { foregroundStart() }
    }

    /// With the lock held.
    private func foregroundStart() -> Bool {
        pendingStart = false
        // The 30-minute rule holds across the app being killed: a cold start after a long absence is
        // a new session, and the campaign that brought the person in is over.
        if state.sessionId == nil { state.sessionId = ids.uuid() } else { endSessionIfAway() }
        state.backgroundAt = nil
        if !optedOut { enqueueIdentify(at: clock.nowMillis()) }
        persist()
        // At every start, the server hears what this device is now — signed in or out. Opted out, an
        // unlink still held is the one thing sent.
        return !optedOut || state.pendingUnlink != nil
    }

    /// The app went to the background. Returns whether to flush — always: what is queued goes now.
    package func background() -> Bool {
        locked {
            state.backgroundAt = clock.nowMillis()
            persist()
        }
        return true
    }

    /// The app came to the foreground. Returns whether to flush.
    package func foreground() -> Bool {
        locked {
            if pendingStart { return foregroundStart() }
            endSessionIfAway()
            state.backgroundAt = nil
            persist()
            return false
        }
    }

    private func endSessionIfAway() {
        guard let away = state.backgroundAt else { return }
        // Wrapping, as Kotlin's does: a time read back from a damaged store must not trap.
        if clock.nowMillis() &- away >= Engine.sessionGapMs {
            state.sessionId = ids.uuid()
            state.campaignId = nil
        }
    }

    /// With the lock held: a notification opened at `at`, after 30 minutes or more in the background,
    /// starts the new session — the person is back, whether or not the platform has said so yet. Rolled
    /// here, coming to the foreground a moment later finds nothing to end (contract §6).
    private func rollSessionIfAway(_ at: Int64) {
        guard let away = state.backgroundAt else { return }
        if at &- away >= Engine.sessionGapMs {
            state.sessionId = ids.uuid()
            state.campaignId = nil
            state.backgroundAt = at
        }
    }

    /// With the lock held: an event made at `at`, after 30 minutes or more in the background with the
    /// app still there — a background task's, say — no longer carries the campaign. It starts no
    /// session of its own; the next one starts when someone uses the app (contract §6).
    private func endCampaignIfAway(_ at: Int64) {
        guard let away = state.backgroundAt else { return }
        if at &- away >= Engine.sessionGapMs, state.campaignId != nil { state.campaignId = nil }
    }

    // — the public API: contract §3. Each returns whether to flush. —

    package func track(_ event: String, properties: [String: JSONValue] = [:], at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        if reserved(event) { return false }
        return enqueueAndCheck("track", event, properties, at)
    }

    package func screen(_ name: String, properties: [String: JSONValue] = [:], at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        if reserved(name) { return false }
        return enqueueAndCheck("screen", name, properties, at)
    }

    private func reserved(_ name: String) -> Bool {
        if name.hasPrefix("$") {
            log.warn("dropped \(name): names starting with $ are reserved for the library")
            return true
        }
        if graphemeCount(name) > Engine.maxName {
            log.warn("dropped an event whose name is over \(Engine.maxName) characters")
            return true
        }
        return false
    }

    private func enqueueAndCheck(_ type: String, _ name: String, _ properties: [String: JSONValue], _ at: Int64) -> Bool {
        locked {
            enqueue(type, name: name, properties: properties, at: at)
            persist()
            return queue.count >= config.flushAt
        }
    }

    package func identify(_ userId: String, traits: [String: JSONValue] = [:], userHash: String? = nil, at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        if codePointCount(userId) > Engine.maxId {
            log.warn("identify ignored: a user id is at most \(Engine.maxId) characters")
            return false
        }
        let hash = (userHash?.isEmpty ?? true) ? nil : userHash
        locked {
            // Someone else, without a sign-out in between: sign the first person out properly (§7).
            let someoneElse = state.userId != nil && state.userId != userId
            if someoneElse { signOut(at) }
            let keepHash = state.userId == userId
            state.userHash = hash ?? (keepHash ? state.userHash : nil)
            state.userId = userId
            let identified = enqueueIdentify(traits: traits, at: at)
            // This person's events start a request of their own, after the sign-out's.
            if someoneElse { startsRequest(identified) }
            persist()
        }
        return true
    }

    /// Signs the user out of this device — contract §9.
    package func reset(at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        locked {
            signOut(at)
            persist()
        }
        return true
    }

    /// A signed-out identify under `anonymousId` that carries nothing but `token` and the library — no
    /// traits, no platform or other device details, no session. It moves the token off the previous
    /// person's device on the server (contract §10).
    private func unlinkEvent(_ at: Int64, anonymousId: String, token: String) -> Queued {
        Queued(at: at, event: Event(
            type: "identify", event: nil, messageId: ids.uuid(), timestamp: isoTimestamp(at),
            anonymousId: anonymousId, userId: nil, userHash: nil, properties: nil, traits: nil,
            context: EventContext(platform: nil, library: library, pushToken: token)
        ))
    }

    /// Contract §9's steps 2–4, with the lock held, all at once. Step 1, sending what the leaving
    /// person did, is the flush that follows: their events are ahead in the queue carrying their ids,
    /// and the sign-out's identify is marked to start a request of its own, so whichever flush sends
    /// them sends them in requests of their own (§9).
    ///
    /// If the server may have this device linked to the person leaving, the sign-out must reach it
    /// (contract §10). Sending, its identify is remembered, so that an `optOut()` discarding it before
    /// it is delivered keeps an unlink in its place. Opted out, nothing is queued; with a push token
    /// known, an unlink is held instead — the only thing sent while opted out.
    private func signOut(_ at: Int64) {
        let linked = state.linked || state.pendingUnlink != nil || state.queuedSignOut.map { queue.contains($0) } == true
        let token = state.pushToken
        let out = optedOut
        state.userId = nil
        state.userHash = nil
        state.campaignId = nil
        state.anonymousId = ids.uuid()
        state.sessionId = ids.uuid()
        let signedOut = enqueueIdentify(at: at)
        startsRequest(signedOut)
        state.linked = false
        state.queuedSignOut = linked && !out ? signedOut : nil
        if linked, out, let token {
            state.pendingUnlink = unlinkEvent(at, anonymousId: state.anonymousId, token: token)
        } else {
            state.pendingUnlink = nil
        }
    }

    /// With the lock held: no request will hold this event together with any before it.
    private func startsRequest(_ messageId: String?) {
        if let messageId { state.requestStarts.append(messageId) }
    }

    package func setPushToken(_ token: String, at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        return locked {
            if token == state.pushToken { return false }
            state.pushToken = token
            enqueueIdentify(at: at)
            persist()
            return true
        }
    }

    /// Firebase has registered the app by its installation id: reported as `setPushToken` does, and
    /// also when unchanged — once a process. The identify sent as the app started carried the id
    /// before Firebase had registered it again, and the server may have asked FCM about it then and
    /// heard "dead"; this report is how it learns to ask again (contract §9).
    package func installationIdRegistered(_ id: String, at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        return locked {
            if id == state.pushToken && reportedRegistration { return false }
            reportedRegistration = true
            state.pushToken = id
            enqueueIdentify(at: at)
            persist()
            return true
        }
    }

    /// A notification was opened: `data` is its FCM data map, `messageId` its FCM message id, which the
    /// map does not carry. Returns the deeplink to take the user to, if any, and whether to flush.
    /// Contract §8.
    package func handleNotificationOpened(_ data: [String: String], messageId: String?, at: Int64? = nil) -> (deeplink: String?, flush: Bool) {
        let at = at ?? clock.nowMillis()
        let counted: Bool = locked {
            // An open counts once, however many times the platform delivers it — remembered in the
            // store, so across relaunches too.
            if let messageId {
                if state.recentOpens.contains(messageId) { return false }
                state.recentOpens = Array((state.recentOpens + [messageId]).suffix(Engine.recentOpens))
            }
            // Someone opened a notification: whatever it was, they are back (contract §6).
            rollSessionIfAway(at)
            let campaign = data["campaign_id"]
            if let campaign {
                state.campaignId = campaign
                enqueue("track", name: "$notification_opened", properties: [:], at: at)
            }
            persist()
            return campaign != nil
        }
        return (data["deeplink"], counted)
    }

    /// Whether an open with this FCM message id has already been counted — so it is acted on once.
    package func alreadyOpened(_ messageId: String) -> Bool {
        locked { state.recentOpens.contains(messageId) }
    }

    /// Whether nothing is sent: the person's recorded choice, or — until they have made one —
    /// `startOptedOut`. The default is never saved as a choice, so an app that switches it off later
    /// starts sending for everyone who never chose (contract §10).
    private static func optedOut(_ state: State, _ config: Configuration) -> Bool {
        state.optedOut || (config.startOptedOut && !state.optedIn)
    }

    /// With the lock held.
    private var optedOut: Bool { Engine.optedOut(state, config) }

    /// A sign-out still queued — its identify not yet delivered, from a device the server may have as
    /// the person's — is not lost with the queue: an unlink under its anonymous id, with its token and
    /// time, is held in its place (contract §10).
    package func optOut() {
        locked {
            if let id = state.queuedSignOut, let signOut = queue.items().first(where: { $0.event.messageId == id }),
               let token = signOut.event.context.pushToken {
                state.pendingUnlink = unlinkEvent(signOut.at, anonymousId: signOut.event.anonymousId, token: token)
            }
            state.queuedSignOut = nil
            state.optedOut = true
            state.optedIn = false
            queue.clear()
            persist()
        }
    }

    /// Records the choice even when sending already — so a later `startOptedOut` leaves this person
    /// in — and, if it was opted out, sends the identify a start would (contract §10).
    package func optIn(at: Int64? = nil) -> Bool {
        let at = at ?? clock.nowMillis()
        return locked {
            let wasOut = optedOut
            state.optedOut = false
            state.optedIn = true
            // The identify sent now is under the same anonymous id, with the token: an unlink still
            // held is superseded by it.
            state.pendingUnlink = nil
            if wasOut { enqueueIdentify(at: at) }
            persist()
            return wasOut
        }
    }

    package var anonymousId: String { locked { state.anonymousId } }
    package var userId: String? { locked { state.userId } }

    // — the queue: contract §5 —

    /// With the lock held. Returns the identify's message id, if it was queued.
    @discardableResult
    private func enqueueIdentify(traits: [String: JSONValue] = [:], at: Int64) -> String? {
        let id = enqueue("identify", name: nil, traits: traits.isEmpty ? nil : traits, withToken: true, at: at)
        // The server may now have this device linked to someone: a reset while opted out unlinks it.
        if id != nil, state.userId != nil { state.linked = true }
        return id
    }

    /// With the lock held. Returns the event's message id, if it was queued.
    @discardableResult
    private func enqueue(_ type: String, name: String?, properties: [String: JSONValue]? = nil,
                         traits: [String: JSONValue]? = nil, withToken: Bool = false, at: Int64) -> String? {
        if optedOut { return nil }
        endCampaignIfAway(at)
        let sessionId: String
        if let current = state.sessionId {
            sessionId = current
        } else {
            sessionId = ids.uuid()
            state.sessionId = sessionId
        }
        let s = state
        let event = Event(
            type: type,
            event: name,
            messageId: ids.uuid(),
            timestamp: isoTimestamp(at),
            anonymousId: s.anonymousId,
            userId: s.userId,
            userHash: s.userId != nil ? s.userHash : nil,
            properties: properties,
            traits: traits,
            context: EventContext(
                platform: device.platform,
                library: library,
                appVersion: device.appVersion,
                osVersion: device.osVersion,
                deviceModel: device.model,
                locale: device.locale,
                timezone: device.timezone,
                sessionId: sessionId,
                campaignId: s.campaignId,
                pushToken: withToken ? s.pushToken : nil
            )
        )
        if event.jsonData.count > Engine.maxEventBytes {
            log.warn("dropped \(name ?? type): larger than 32 KB")
            return nil
        }
        queue.add(Queued(at: at, event: event))
        if nextStartsRequest {
            nextStartsRequest = false
            startsRequest(event.messageId)
        }
        if queue.count > config.maxQueueSize {
            let over = queue.count - config.maxQueueSize
            queue.remove(queue.oldest(over))
            // Said when it starts, and then every thousand: not once per event.
            if dropped == 0 || (dropped + Int64(over)) / 1000 > dropped / 1000 {
                log.warn("queue full: \(dropped + Int64(over)) events dropped so far, the oldest first")
            }
            dropped += Int64(over)
        }
        return event.messageId
    }

    /// Saves what this call changed: the state first, then the queue's log (see `QueueLog`). With the
    /// lock held; every change to the state or the queue is followed by it, in the same hold.
    private func persist() {
        let text = JSONText.string(state.json)
        // Most calls only queue an event: the state is unchanged, and not written again.
        if text != savedState {
            do {
                try storage.saveState(text)
                savedState = text
                saveFailing = false
            } catch {
                // Kept in memory and sent from there; saved again at the next call. The log is not
                // written ahead of it — the two stay as they were, together.
                if !saveFailing { log.warn("could not save the library's store, carrying on in memory: \(error)") }
                saveFailing = true
                queue.discard()
                return
            }
        }
        queue.commit()
    }

    /// Called by the platform every second, and by the conformance driver as it moves its clock.
    /// Returns whether to flush.
    package func tick() -> Bool {
        let now = clock.nowMillis()
        return locked {
            if optedOut ? state.pendingUnlink == nil : queue.isEmpty { return false }
            if retryAt != 0 { return now >= retryAt }
            return now - lastFlushAt >= Int64(min(config.flushIntervalSeconds, Engine.maxSettingSeconds)) * 1000
        }
    }

    // — sending —

    /// Sends what is queued, as far as the server lets it. Returns how many events it confirmed.
    @discardableResult
    package func flush() async -> Int {
        await flushLock.acquire()
        defer { flushLock.release() }
        return await drain()
    }

    private enum Outcome { case remove, split, keep }

    private func drain() async -> Int {
        var confirmed = 0
        while true {
            let batch: [Queued]? = locked {
                let now = clock.nowMillis()
                if stopped || now < pausedUntil || now < retryAt { return nil }
                // Opted out, the one thing sent is an unlink, on its own (contract §10).
                if optedOut {
                    guard let unlink = state.pendingUnlink else { return nil }
                    lastFlushAt = now
                    return [unlink]
                }
                if queue.isEmpty { return nil }
                lastFlushAt = now
                // Too old to send usefully: see spec/decisions.md.
                let stale = queue.items().filter { now &- $0.at > Engine.maxAgeMs }
                if !stale.isEmpty { queue.remove(stale.map(\.event.messageId)) }
                let next = nextBatch(queue.items())
                persist()
                return next
            }
            guard let batch else { return confirmed }

            let outcome = await send(batch.map(\.event))

            locked {
                // Removed by message_id, not by position: while the request was out the queue may have
                // changed — a full queue drops its oldest, which may be the very events sent.
                let sent = batch.map(\.event.messageId)
                // Only if it is still the one held: a reset or optIn while it was out replaced it.
                func removeUnlink() {
                    if let held = state.pendingUnlink, sent.contains(held.event.messageId) { state.pendingUnlink = nil }
                    if let held = state.queuedSignOut, sent.contains(held) { state.queuedSignOut = nil }
                }
                switch outcome {
                case .remove:
                    queue.remove(sent)
                    removeUnlink()
                    retryAt = 0
                    attempt = 0
                    batchLimit = Engine.maxPerRequest
                    confirmed += batch.count
                case .split:
                    if batch.count == 1 {
                        log.warn("dropped \(batch[0].event.event ?? batch[0].event.type): the server refused it as too large")
                        queue.remove(sent)
                        removeUnlink()
                    } else {
                        batchLimit = max(1, batch.count / 2)
                    }
                case .keep:
                    break
                }
                persist()
            }
            if case .keep = outcome { return confirmed }
        }
    }

    /// With the lock held: the oldest events, up to the batch limit — stopping short of an event marked
    /// to start a request of its own (a sign-out's identify, and the next person's).
    private func nextBatch(_ queued: [Queued]) -> [Queued]? {
        if !state.requestStarts.isEmpty {
            // Marks whose events have left the queue are done with.
            let live = state.requestStarts.filter { queue.contains($0) }
            if live.count != state.requestStarts.count { state.requestStarts = live }
        }
        let starts = Set(state.requestStarts)
        var batch: [Queued] = []
        for item in queued {
            if batch.count == batchLimit { break }
            if !batch.isEmpty, starts.contains(item.event.messageId) { break }
            batch.append(item)
        }
        return batch.isEmpty ? nil : batch
    }

    private func send(_ batch: [Event]) async -> Outcome {
        let body = Batch(batch: batch).jsonData
        log.debug("sending \(batch.count) events: \(String(data: body, encoding: .utf8) ?? "")")
        let answer = await transport.post(
            url: "\(config.endpoint)/v1/ingest",
            apiKey: config.apiKey,
            body: body,
            gzip: body.count > Engine.compressOverBytes,
            timeoutMillis: Int64(min(config.requestTimeoutSeconds, Engine.maxSettingSeconds)) * 1000
        )
        let text = answer.body ?? ""
        guard let status = answer.status else {
            log.debug("no answer from \(config.endpoint): keeping the batch")
            backoff(nil)
            return .keep
        }
        switch status {
        case 202:
            if text.contains("\"results\":[{") { log.warn("events rejected or warned: \(text)") }
            return .remove
        case 422:
            log.warn("every event in the batch was rejected: \(text)")
            return .remove
        case 413:
            return .split
        case 401, 403:
            locked { stopped = true }
            log.warn("sending stopped until the app restarts: \(status) \(text)")
            return .keep
        case 402:
            log.warn("the project is over its quota: pausing sending for an hour")
            locked { pausedUntil = clock.nowMillis() + Engine.quotaPauseMs }
            return .keep
        case 400, 415:
            // The request was wrong, and sending it again would get the same answer.
            log.warn("request refused (\(status) \(text)): this is a bug in the library")
            return .remove
        case 408, 429, 500...:
            log.debug("the server is busy (\(status)): keeping the batch")
            // Capped before it is multiplied: Swift traps on overflow, and a header is whatever a
            // server or a proxy sends.
            backoff(answer.retryAfterSeconds.flatMap { $0 > 0 ? min($0, Engine.retryAfterCapMs / 1000) * 1000 : nil })
            return .keep
        default:
            // A 404, a redirect, a 200 — not Harkstar answering: a proxy, a wrong endpoint, a deploy in
            // progress. Keep the events and try again.
            log.warn("unexpected answer \(status) from \(config.endpoint): keeping the batch")
            backoff(nil)
            return .keep
        }
    }

    private func backoff(_ retryAfterMillis: Int64?) {
        locked {
            let wait: Double
            if let retryAfterMillis {
                // A minimum: plus up to 20% so phones told the same number spread out; at most an hour.
                wait = Double(min(retryAfterMillis, Engine.retryAfterCapMs)) * (1 + random.nextDouble() * 0.2)
            } else {
                let base = min(1000.0 * pow(2.0, Double(attempt)), Engine.backoffCapMs)
                wait = base * (1 + (random.nextDouble() * 0.4 - 0.2))
            }
            attempt += 1
            retryAt = clock.nowMillis() + Int64(wait.rounded())
        }
    }
}
