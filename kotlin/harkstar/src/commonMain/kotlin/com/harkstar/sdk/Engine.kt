package com.harkstar.sdk

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToLong

/** The library's settings — contract §2. */
internal class Configuration(
    val apiKey: String,
    val endpoint: String = "https://ingest.harkstar.com",
    val flushAt: Int = 20,
    val flushIntervalSeconds: Int = 10,
    val maxQueueSize: Int = 10_000,
    val requestTimeoutSeconds: Int = 30,
    /**
     * Until the person has made a choice — [Engine.optIn] or [Engine.optOut] — behave as opted out:
     * nothing is queued or sent, not even the start's identify (contract §10).
     */
    val startOptedOut: Boolean = false,
)

/** A secret key in an app can be read by anyone who unpacks it — contract §2. */
public class SecretKeyException :
    IllegalArgumentException(
        "A secret key (sk_…) must never be put in an app: anyone can read it out. " +
            "Create a publishable key (pk_live_…) under API keys in the Harkstar dashboard.",
    )

/**
 * The client contract (`spec/contract.md`), independent of any platform.
 *
 * Everything that happens is driven from outside: calls from the app, the app going to the
 * background and coming back, and [tick] — which a platform calls every second, and the conformance
 * driver calls as it moves its clock. Nothing here sleeps or starts a timer, which is what lets the
 * scenarios run a week of retries in a second.
 *
 * Each call's time is the time it was made: a platform that runs these on a background queue passes
 * the time it captured on the caller's thread as `at`.
 *
 * **Every call must be made from one serial dispatcher** — one thread, or `limitedParallelism(1)` —
 * and must never run in parallel: the retry state assumes it. A platform enforces this in its facade,
 * not by locking each field.
 *
 * Calls do interleave at their suspension points: a flush waits on the network while the next call
 * runs. So every call makes all its changes to the state — reads, decides and writes — before it first
 * waits on anything, and only then flushes. A call that waited first and changed the state afterwards
 * would let the calls made after it run against the state before it: a `track` after `reset()` would
 * go out under the user who had just signed out. For the same reason a confirmed batch is removed by
 * `message_id`, not by position.
 *
 * Nothing here throws to the app for an ordinary failure — a full disk, a corrupt store, a network
 * error: each is logged, and the library carries on.
 */
internal class Engine(
    private val config: Configuration,
    private val device: Device,
    private val library: Pair<String, String>,
    private val transport: Transport,
    private val storage: Storage,
    private val clock: Clock,
    private val ids: Ids,
    private val random: Randomness,
    private val log: Log,
) {
    private companion object {
        const val SESSION_GAP_MS = 30 * 60 * 1000L
        const val MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000L
        const val MAX_EVENT_BYTES = 32 * 1024
        const val MAX_PER_REQUEST = 100
        const val COMPRESS_OVER_BYTES = 1024
        const val BACKOFF_CAP_MS = 5 * 60 * 1000L
        const val RETRY_AFTER_CAP_MS = 60 * 60 * 1000L
        const val QUOTA_PAUSE_MS = 60 * 60 * 1000L
        const val RECENT_OPENS = 50
        const val MAX_NAME = 128
        const val MAX_ID = 255
    }

    private val json = Json {
        explicitNulls = false
        ignoreUnknownKeys = true
        encodeDefaults = false
    }

    /** Guards [state]: held briefly, never across a request. */
    private val stateLock = Mutex()

    /** One flush at a time. */
    private val flushLock = Mutex()

    private var state: State

    /** What is queued: in memory, and on disk as a log (see [QueueLog]). */
    private val queue: QueueLog

    /** The state as last saved, so an unchanged state is not written again. */
    private var savedState: String? = null

    /**
     * The next event queued starts a request of its own. Set at start when the state marks an event
     * that never reached the log — a sign-out's identify, lost with a process killed between the two
     * files — so that what the leaving person did still goes in requests of its own (contract §9).
     */
    private var nextStartsRequest = false

    /**
     * Events dropped from a full queue, for this run of the app. Kept out of the saved state: on a
     * phone offline for days it changes with every event, and would have the state rewritten each time.
     */
    private var dropped = 0L

    // For this run of the app only: a restart clears them (contract §5, decisions).
    private var stopped = false
    private var pausedUntil = 0L
    private var retryAt = 0L
    private var attempt = 0
    private var batchLimit = MAX_PER_REQUEST
    private var lastFlushAt: Long

    /** Whether this process has reported an installation id since Firebase registered the app by it. */
    private var reportedRegistration = false
    private var pendingStart = false

    /** Whether the last save failed, so a full disk is reported once rather than on every call. */
    private var saveFailing = false

    init {
        if (config.apiKey.startsWith("sk_")) throw SecretKeyException()
        state = load() ?: State(anonymousId = ids.uuid())
        queue = QueueLog(storage, json, log).also { it.load() }
        // Opted out, the queue is empty: a clear the last run could not save is made now — or what was
        // queued before an app switched startOptedOut on, with no choice made yet.
        if (optedOut && !queue.isEmpty()) queue.clear()
        // Sending, nothing is held back for an unlink: the start's identify does its work. Only an app
        // that switched startOptedOut off for people who never chose gets here with one.
        if (!optedOut && state.pendingUnlink != null) state = state.copy(pendingUnlink = null)
        queue.commit()
        val queued = queue.ids()
        if (state.requestStarts.any { it !in queued }) {
            nextStartsRequest = true
            state = state.copy(requestStarts = state.requestStarts.filter { it in queued })
        }
        lastFlushAt = clock.nowMillis()
    }

    private fun load(): State? {
        val text = try {
            storage.loadState()
        } catch (e: Exception) {
            log.warn("could not read the library's store, starting afresh: $e")
            return null
        } ?: return null
        return try {
            json.decodeFromString(State.serializer(), text)
        } catch (e: Exception) {
            // A new anonymous id, signed out, nothing queued: the device is new to the server.
            log.warn("the library's store could not be read, starting afresh: $e")
            null
        }
    }

    // — lifecycle —

    /**
     * The process starting. A launch in the background — to deliver a push, a silent notification or
     * a background fetch — loads state and nothing more; the start proper happens when the app first
     * comes to the foreground (contract §7).
     */
    suspend fun start(inBackground: Boolean = false) {
        if (inBackground) {
            pendingStart = true
            return
        }
        foregroundStart()
    }

    private suspend fun foregroundStart() {
        val sending = stateLock.withLock {
            pendingStart = false
            // The 30-minute rule holds across the app being killed: a cold start after a long
            // absence is a new session, and the campaign that brought the person in is over.
            state = if (state.sessionId == null) state.copy(sessionId = ids.uuid()) else endSessionIfAway(state)
            state = state.copy(backgroundAt = null)
            if (!optedOut) enqueueIdentify(at = clock.nowMillis())
            persist()
            !optedOut || state.pendingUnlink != null
        }
        // At every start, the server hears what this device is now — signed in or out.
        if (sending) flush()
    }

    suspend fun background() {
        stateLock.withLock {
            state = state.copy(backgroundAt = clock.nowMillis())
            persist()
        }
        flush()
    }

    suspend fun foreground() {
        if (pendingStart) return foregroundStart()
        stateLock.withLock {
            state = endSessionIfAway(state).copy(backgroundAt = null)
            persist()
        }
    }

    private fun endSessionIfAway(s: State): State {
        val away = s.backgroundAt ?: return s
        return if (clock.nowMillis() - away >= SESSION_GAP_MS) s.copy(sessionId = ids.uuid(), campaignId = null) else s
    }

    /**
     * With [stateLock] held: a notification opened at [at], after 30 minutes or more in the
     * background, starts the new session — the person is back, whether or not the platform has said
     * so yet. A platform may report a tap before the app counts as in the foreground: rolled over
     * only then, the session would end just after the open and take its campaign with it. Rolled
     * here, coming to the foreground a moment later finds nothing to end (contract §6).
     */
    private fun rollSessionIfAway(at: Long) {
        val away = state.backgroundAt ?: return
        if (at - away >= SESSION_GAP_MS) {
            state = state.copy(sessionId = ids.uuid(), campaignId = null, backgroundAt = at)
        }
    }

    /**
     * With [stateLock] held: an event made at [at], after 30 minutes or more in the background, with
     * the app still there — a background task's, say — no longer carries the campaign: the session
     * it belonged to is over. It starts no session of its own, since nobody is using the app; the
     * next one starts when someone does (contract §6).
     */
    private fun endCampaignIfAway(at: Long) {
        val away = state.backgroundAt ?: return
        if (at - away >= SESSION_GAP_MS && state.campaignId != null) state = state.copy(campaignId = null)
    }

    // — the public API: contract §3 —

    suspend fun track(event: String, properties: Map<String, Any?> = emptyMap(), at: Long = clock.nowMillis()) {
        if (reserved(event)) return
        enqueueAndMaybeFlush("track", event, toJsonObject(properties), at)
    }

    suspend fun screen(name: String, properties: Map<String, Any?> = emptyMap(), at: Long = clock.nowMillis()) {
        if (reserved(name)) return
        enqueueAndMaybeFlush("screen", name, toJsonObject(properties), at)
    }

    private fun reserved(name: String): Boolean = when {
        name.startsWith("$") -> {
            log.warn("dropped $name: names starting with $ are reserved for the library")
            true
        }
        graphemeCount(name) > MAX_NAME -> {
            log.warn("dropped an event whose name is over $MAX_NAME characters")
            true
        }
        else -> false
    }

    private suspend fun enqueueAndMaybeFlush(type: String, name: String, properties: JsonObject, at: Long) {
        val due = stateLock.withLock {
            enqueue(type, name, properties = properties, at = at)
            persist()
            queue.size >= config.flushAt
        }
        if (due) flush()
    }

    suspend fun identify(
        userId: String,
        traits: Map<String, Any?> = emptyMap(),
        userHash: String? = null,
        at: Long = clock.nowMillis(),
    ) {
        if (codePointCount(userId) > MAX_ID) {
            log.warn("identify ignored: a user id is at most $MAX_ID characters")
            return
        }
        val hash = userHash?.takeIf { it.isNotEmpty() }
        stateLock.withLock {
            // Someone else, without a sign-out in between: sign the first person out properly (§7).
            val someoneElse = state.userId != null && state.userId != userId
            if (someoneElse) signOut(at)
            val keepHash = state.userId == userId
            state = state.copy(
                userId = userId,
                userHash = hash ?: if (keepHash) state.userHash else null,
            )
            val identified = enqueueIdentify(toJsonObject(traits), at)
            // This person's events start a request of their own, after the sign-out's.
            if (someoneElse) startsRequest(identified)
            persist()
        }
        flush()
    }

    /** Signs the user out of this device — contract §9. */
    suspend fun reset(at: Long = clock.nowMillis()) {
        stateLock.withLock {
            signOut(at)
            persist()
        }
        flush()
    }

    /**
     * A signed-out identify under [anonymousId] that carries nothing but [token] and the library — no
     * traits, no platform or other device details, no session. It moves the token off the previous
     * person's device on the server (contract §10).
     */
    private fun unlinkEvent(at: Long, anonymousId: String, token: String): Queued = Queued(
        at,
        Event(
            type = "identify",
            message_id = ids.uuid(),
            timestamp = isoTimestamp(at),
            anonymous_id = anonymousId,
            context = Context(library = LibraryInfo(library.first, library.second), push_token = token),
        ),
    )

    /**
     * Contract §9's steps 2–4, with [stateLock] held, all at once: nothing here waits for anything, so
     * a call made just after `reset()` sees the person gone — even while step 1, sending what they
     * did, is still waiting on the network.
     *
     * Step 1 is the flush that follows. The leaving person's events are ahead in the queue, carrying
     * their ids, so when they are sent makes no difference to whose they are; and the sign-out's
     * identify is marked to start a request of its own, so that whichever flush sends them — this
     * one, or one already under way — sends them in requests of their own (§9).
     *
     * If the server may have this device linked to the person leaving, the sign-out must reach it
     * (contract §10). Sending, its identify is remembered, so that an `optOut()` discarding it before
     * it is delivered keeps an unlink in its place. Opted out, nothing is queued; with a push token
     * known, an unlink is held instead — the only thing sent while opted out.
     */
    private fun signOut(at: Long) {
        val linked = state.linked || state.pendingUnlink != null ||
            state.queuedSignOut?.let { it in queue.ids() } == true
        val token = state.pushToken
        val out = optedOut
        state = state.copy(
            userId = null,
            userHash = null,
            campaignId = null,
            anonymousId = ids.uuid(),
            sessionId = ids.uuid(),
        )
        val signedOut = enqueueIdentify(at = at)
        startsRequest(signedOut)
        state = state.copy(
            linked = false,
            queuedSignOut = if (linked && !out) signedOut else null,
            pendingUnlink = if (linked && out && token != null) unlinkEvent(at, state.anonymousId, token) else null,
        )
    }

    /** With [stateLock] held: no request will hold this event together with any before it. */
    private fun startsRequest(messageId: String?) {
        if (messageId != null) state = state.copy(requestStarts = state.requestStarts + messageId)
    }

    suspend fun setPushToken(token: String, at: Long = clock.nowMillis()) {
        val changed = stateLock.withLock {
            if (token == state.pushToken) return@withLock false
            state = state.copy(pushToken = token)
            enqueueIdentify(at = at)
            persist()
            true
        }
        if (changed) flush()
    }

    /**
     * Firebase has registered the app by its installation id: reported as [setPushToken] does, and
     * also when unchanged — once a process. The identify sent as the app started carried the id
     * before Firebase had registered it again, and the server may have asked FCM about it then and
     * heard "dead"; this report is how it learns to ask again (contract §9).
     */
    suspend fun installationIdRegistered(id: String, at: Long = clock.nowMillis()) {
        val reported = stateLock.withLock {
            if (id == state.pushToken && reportedRegistration) return@withLock false
            reportedRegistration = true
            state = state.copy(pushToken = id)
            enqueueIdentify(at = at)
            persist()
            true
        }
        if (reported) flush()
    }

    /**
     * A notification was opened: [data] is its FCM data map, [messageId] its FCM message id, which
     * the map does not carry. Returns the deeplink to take the user to, if any. Contract §8.
     */
    suspend fun handleNotificationOpened(
        data: Map<String, String>,
        messageId: String?,
        at: Long = clock.nowMillis(),
    ): String? {
        val counted = stateLock.withLock {
            // An open counts once, however many times the platform delivers it — remembered in the
            // store, so across relaunches too.
            if (messageId != null) {
                if (messageId in state.recentOpens) return@withLock false
                state = state.copy(recentOpens = (state.recentOpens + messageId).takeLast(RECENT_OPENS))
            }
            // Someone opened a notification: whatever it was, they are back (contract §6).
            rollSessionIfAway(at)
            val campaign = data["campaign_id"]
            if (campaign != null) {
                state = state.copy(campaignId = campaign)
                enqueue("track", "\$notification_opened", properties = JsonObject(emptyMap()), at = at)
            }
            persist()
            campaign != null
        }
        if (counted) flush()
        return data["deeplink"]
    }

    /** Whether an open with this FCM message id has already been counted — so it is acted on once. */
    suspend fun alreadyOpened(messageId: String): Boolean = stateLock.withLock { messageId in state.recentOpens }

    /**
     * Whether nothing is sent: the person's recorded choice, or — until they have made one —
     * [Configuration.startOptedOut]. The default is never saved as a choice, so an app that switches
     * it off later starts sending for everyone who never chose (contract §10).
     */
    private val optedOut: Boolean
        get() = state.optedOut || (config.startOptedOut && !state.optedIn)

    /**
     * A sign-out still queued — its identify not yet delivered, from a device the server may have as
     * the person's — is not lost with the queue: an unlink under its anonymous id, with its token and
     * time, is held in its place (contract §10).
     */
    suspend fun optOut() {
        stateLock.withLock {
            val signOut = state.queuedSignOut?.let { id -> queue.items().find { it.event.message_id == id } }
            val token = signOut?.event?.context?.push_token
            state = state.copy(
                optedOut = true,
                optedIn = false,
                queuedSignOut = null,
                pendingUnlink = if (signOut != null && token != null) {
                    unlinkEvent(signOut.at, signOut.event.anonymous_id, token)
                } else {
                    state.pendingUnlink
                },
            )
            queue.clear()
            persist()
        }
    }

    /**
     * Records the choice even when sending already — so a later startOptedOut leaves this person in —
     * and, if it was opted out, sends the identify a start would (contract §10).
     */
    suspend fun optIn(at: Long = clock.nowMillis()) {
        val resumed = stateLock.withLock {
            val wasOut = optedOut
            // The identify sent now is under the same anonymous id, with the token: an unlink still
            // held is superseded by it.
            state = state.copy(optedOut = false, optedIn = true, pendingUnlink = null)
            if (wasOut) enqueueIdentify(at = at)
            persist()
            wasOut
        }
        if (resumed) flush()
    }

    /**
     * This install's anonymous id, as it is now — asked in call order, so after a [reset] queued
     * before it, the new one (contract §7, `anonymousId`).
     */
    suspend fun anonymousId(): String = stateLock.withLock { state.anonymousId }

    suspend fun userId(): String? = stateLock.withLock { state.userId }

    // — the queue: contract §5 —

    /** Called with [stateLock] held. Returns the identify's message id, if it was queued. */
    private fun enqueueIdentify(traits: JsonObject? = null, at: Long): String? {
        val id = enqueue("identify", null, traits = traits?.takeIf { it.isNotEmpty() }, withToken = true, at = at)
        if (id != null && state.userId != null && !state.linked) state = state.copy(linked = true)
        return id
    }

    /** Called with [stateLock] held. Returns the event's message id, if it was queued. */
    private fun enqueue(
        type: String,
        name: String?,
        properties: JsonObject? = null,
        traits: JsonObject? = null,
        withToken: Boolean = false,
        at: Long,
    ): String? {
        if (optedOut) return null
        endCampaignIfAway(at)
        val s = state
        val sessionId = s.sessionId ?: ids.uuid().also { state = state.copy(sessionId = it) }
        val event = Event(
            type = type,
            event = name,
            message_id = ids.uuid(),
            timestamp = isoTimestamp(at),
            anonymous_id = s.anonymousId,
            user_id = s.userId,
            user_hash = if (s.userId != null) s.userHash else null,
            properties = properties,
            traits = traits,
            context = Context(
                platform = device.platform,
                library = LibraryInfo(library.first, library.second),
                app_version = device.appVersion,
                os_version = device.osVersion,
                device_model = device.model,
                locale = device.locale,
                timezone = device.timezone,
                session_id = sessionId,
                campaign_id = s.campaignId,
                push_token = if (withToken) s.pushToken else null,
            ),
        )
        if (json.encodeToString(Event.serializer(), event).encodeToByteArray().size > MAX_EVENT_BYTES) {
            log.warn("dropped ${name ?: type}: larger than 32 KB")
            return null
        }
        queue.add(Queued(at, event))
        if (nextStartsRequest) {
            nextStartsRequest = false
            startsRequest(event.message_id)
        }
        if (queue.size > config.maxQueueSize) {
            val over = queue.size - config.maxQueueSize
            queue.remove(queue.oldest(over))
            // Said when it starts, and then every thousand: not once per event.
            if (dropped == 0L || (dropped + over) / 1000 > dropped / 1000) {
                log.warn("queue full: ${dropped + over} events dropped so far, the oldest first")
            }
            dropped += over
        }
        return event.message_id
    }

    /** Called with [stateLock] held. */
    /**
     * Saves what this call changed: the state first, then the queue's log (see [QueueLog]). With
     * [stateLock] held; every change to the state or the queue is followed by it, in the same hold.
     */
    private fun persist() {
        val text = json.encodeToString(State.serializer(), state)
        // Most calls only queue an event: the state is unchanged, and not written again.
        if (text != savedState) {
            try {
                storage.saveState(text)
                savedState = text
                saveFailing = false
            } catch (e: Exception) {
                // Kept in memory and sent from there; saved again at the next call. The log is not
                // written ahead of it — the two stay as they were, together.
                if (!saveFailing) log.warn("could not save the library's store, carrying on in memory: $e")
                saveFailing = true
                queue.discard()
                return
            }
        }
        queue.commit()
    }

    /** Called by the platform every second, and by the conformance driver as it moves its clock. */
    suspend fun tick() {
        val now = clock.nowMillis()
        val due = stateLock.withLock {
            when {
                (if (optedOut) state.pendingUnlink == null else queue.isEmpty()) -> false
                retryAt != 0L -> now >= retryAt
                else -> now - lastFlushAt >= config.flushIntervalSeconds * 1000L
            }
        }
        if (due) flush()
    }

    // — sending —

    /** Sends what is queued, as far as the server lets it. Returns how many events it confirmed. */
    suspend fun flush(): Int = flushLock.withLock { drain() }

    private suspend fun drain(): Int {
        var confirmed = 0
        while (true) {
            val batch = stateLock.withLock {
                val now = clock.nowMillis()
                if (stopped || now < pausedUntil || now < retryAt) return@withLock null
                // Opted out, the one thing sent is an unlink, on its own (contract §10).
                if (optedOut) {
                    val unlink = state.pendingUnlink ?: return@withLock null
                    lastFlushAt = now
                    return@withLock listOf(unlink)
                }
                if (queue.isEmpty()) return@withLock null
                lastFlushAt = now
                // Too old to send usefully: see spec/decisions.md.
                val (fresh, stale) = queue.items().partition { now - it.at <= MAX_AGE_MS }
                if (stale.isNotEmpty()) queue.remove(stale.map { it.event.message_id })
                nextBatch(fresh).also { persist() }
            } ?: return confirmed

            val outcome = send(batch.map { it.event })

            stateLock.withLock {
                // Removed by message_id, not by position: while the request was out the queue may
                // have changed — a full queue drops its oldest, which may be the very events sent.
                val sent = batch.map { it.event.message_id }.toSet()
                // Only if it is still the one held: a reset or optIn while it was out replaced it.
                fun removeUnlink() {
                    if (state.pendingUnlink?.event?.message_id in sent) state = state.copy(pendingUnlink = null)
                    if (state.queuedSignOut in sent) state = state.copy(queuedSignOut = null)
                }
                when (outcome) {
                    Outcome.REMOVE -> {
                        queue.remove(sent)
                        removeUnlink()
                        retryAt = 0
                        attempt = 0
                        batchLimit = MAX_PER_REQUEST
                        confirmed += batch.size
                    }
                    Outcome.SPLIT ->
                        if (batch.size == 1) {
                            log.warn("dropped ${batch[0].event.event ?: batch[0].event.type}: the server refused it as too large")
                            queue.remove(sent)
                            removeUnlink()
                        } else {
                            batchLimit = max(1, floor(batch.size / 2.0).toInt())
                        }
                    Outcome.KEEP -> Unit
                }
                persist()
            }
            if (outcome == Outcome.KEEP) return confirmed
        }
    }

    /**
     * With [stateLock] held: the oldest events, up to the batch limit — stopping short of an event
     * marked to start a request of its own (a sign-out's identify, and the next person's).
     */
    private fun nextBatch(queued: List<Queued>): List<Queued>? {
        val starts = state.requestStarts
        if (starts.isNotEmpty()) {
            // Marks whose events have left the queue are done with.
            val ids = queue.ids()
            val live = starts.filter { it in ids }
            if (live.size != starts.size) state = state.copy(requestStarts = live)
        }
        val batch = ArrayList<Queued>()
        for (item in queued) {
            if (batch.size == batchLimit) break
            if (batch.isNotEmpty() && item.event.message_id in state.requestStarts) break
            batch += item
        }
        return batch.takeIf { it.isNotEmpty() }
    }

    private enum class Outcome { REMOVE, SPLIT, KEEP }

    private suspend fun send(batch: List<Event>): Outcome {
        val body = json.encodeToString(Batch.serializer(), Batch(batch)).encodeToByteArray()
        log.debug("sending ${batch.size} events: ${body.decodeToString()}")
        val answer = transport.post(
            url = "${config.endpoint}/v1/ingest",
            apiKey = config.apiKey,
            body = body,
            gzip = body.size > COMPRESS_OVER_BYTES,
            timeoutMillis = config.requestTimeoutSeconds * 1000L,
        )
        val status = answer.status
        return when {
            status == null -> {
                log.debug("no answer from ${config.endpoint}: keeping the batch")
                backoff(null)
                Outcome.KEEP
            }
            status == 202 -> {
                if (answer.body?.contains("\"results\":[{") == true) log.warn("events rejected or warned: ${answer.body}")
                Outcome.REMOVE
            }
            status == 422 -> {
                log.warn("every event in the batch was rejected: ${answer.body}")
                Outcome.REMOVE
            }
            status == 413 -> Outcome.SPLIT
            status == 401 || status == 403 -> {
                stopped = true
                log.warn("sending stopped until the app restarts: $status ${answer.body}")
                Outcome.KEEP
            }
            status == 402 -> {
                log.warn("the project is over its quota: pausing sending for an hour")
                pausedUntil = clock.nowMillis() + QUOTA_PAUSE_MS
                Outcome.KEEP
            }
            status == 400 || status == 415 -> {
                // The request was wrong, and sending it again would get the same answer.
                log.warn("request refused ($status ${answer.body}): this is a bug in the library")
                Outcome.REMOVE
            }
            status == 408 || status == 429 || status >= 500 -> {
                log.debug("the server is busy ($status): keeping the batch")
                backoff(answer.retryAfterSeconds?.takeIf { it > 0 }?.let { it * 1000 })
                Outcome.KEEP
            }
            else -> {
                // A 404, a redirect, a 200 — not Harkstar answering: a proxy, a wrong endpoint, a
                // deploy in progress. Keep the events and try again.
                log.warn("unexpected answer $status from ${config.endpoint}: keeping the batch")
                backoff(null)
                Outcome.KEEP
            }
        }
    }

    /** Called with no lock needed: only [drain] calls it, under [flushLock]. */
    private fun backoff(retryAfterMillis: Long?) {
        val wait = if (retryAfterMillis != null) {
            // A minimum: plus up to 20% so phones told the same number spread out; at most an hour.
            min(retryAfterMillis, RETRY_AFTER_CAP_MS) * (1 + random.nextDouble() * 0.2)
        } else {
            val base = min(1000.0 * 2.0.pow(attempt), BACKOFF_CAP_MS.toDouble())
            base * (1 + (random.nextDouble() * 0.4 - 0.2))
        }
        attempt += 1
        retryAt = clock.nowMillis() + wait.roundToLong()
    }
}
