package com.harkstar.sdk

import kotlinx.coroutines.runBlocking
import java.io.IOException
import java.nio.file.Files
import java.util.UUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The queue on disk: what it costs to add to, and what survives a crash. */
class QueueLogTest {
    /** Counts what is written. */
    private open class Counting : Storage {
        var state: String? = null
        val log = StringBuilder()
        var written = 0L
        var failNext = 0
        var stateSaves = 0
        var rewrites = 0
        override fun loadState() = state
        override fun saveState(value: String) {
            state = value
            written += value.length
            stateSaves++
        }
        override fun readLog(line: (String) -> Unit) = log.split('\n').forEach(line)
        override fun appendLog(text: String) {
            if (failNext > 0) {
                failNext--
                throw IOException("ENOSPC")
            }
            log.append(text)
            written += text.length
        }
        override fun replaceLog(text: String) {
            rewrites++
            if (failNext > 0) {
                failNext--
                throw IOException("ENOSPC")
            }
            log.setLength(0)
            log.append(text)
            written += text.length
        }
    }

    private class Quiet : Log {
        val warnings = mutableListOf<String>()
        override fun debug(message: String) = Unit
        override fun warn(message: String) {
            warnings += message
        }
    }

    private fun engine(storage: Storage, log: Log = Quiet(), transport: Transport = offline) = Engine(
        config = Configuration(apiKey = "pk_live_test", endpoint = "http://unused", flushAt = Int.MAX_VALUE),
        device = FixedDevice("android", "3.1.0", "14", "Pixel 8", "en-US", "Asia/Dhaka"),
        library = "harkstar-android" to "0.0.0-test",
        transport = transport,
        storage = storage,
        clock = object : Clock {
            override fun nowMillis() = System.currentTimeMillis()
        },
        ids = object : Ids {
            override fun uuid() = UUID.randomUUID().toString()
        },
        random = object : Randomness {
            override fun nextDouble() = 0.5
        },
        log = log,
    )

    private val offline = object : Transport {
        override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long) = Answer(null, null, null)
    }

    private val accepting = object : Transport {
        override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long) = Answer(202, null, "{}")
    }

    /** Accepts everything, and keeps each request's events. */
    private class Recording : Transport {
        val requests = mutableListOf<List<kotlinx.serialization.json.JsonObject>>()
        override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long): Answer {
            requests += kotlinx.serialization.json.Json.parseToJsonElement(body.decodeToString())
                .let { it as kotlinx.serialization.json.JsonObject }["batch"]!!
                .let { it as kotlinx.serialization.json.JsonArray }
                .map { it as kotlinx.serialization.json.JsonObject }
            return Answer(202, null, "{}")
        }
    }

    private val kotlinx.serialization.json.JsonObject.user: String?
        get() = (this["user_id"] as? kotlinx.serialization.json.JsonPrimitive)?.content

    private val properties = mapOf("sku" to "X1", "price" to 12.5)

    /** A phone offline long enough to fill the queue: each event costs about its own size, not the queue's. */
    @Test
    fun aFullQueueCostsAboutAnEventPerEvent() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        repeat(10_000) { e.track("add_to_cart", properties) }
        val eventSize = storage.log.length / 10_000
        storage.written = 0
        storage.stateSaves = 0
        repeat(15_000) { e.track("add_to_cart", properties) }
        val perEvent = storage.written / 15_000
        // An event added, the oldest's removal noted, and the log rewritten now and then.
        assertTrue(perEvent < eventSize * 4, "$perEvent characters written per event, for events of $eventSize")
        println("queue full: $perEvent characters written per event, for events of $eventSize")
        // The state is not rewritten for each event the full queue drops.
        assertEquals(0, storage.stateSaves, "state saves while the queue was full")
        // And the log does not grow without end: rewritten once removals outnumber what is queued, it
        // stays under twice the queue's own size.
        assertTrue(storage.log.length < eventSize * 10_000 * 2, "a log of ${storage.log.length} characters")
    }

    @Test
    fun theQueueSurvivesARestartInOrder() = runBlocking {
        val storage = Counting()
        engine(storage).run {
            repeat(5) { track("e$it") }
        }
        val after = engine(storage)
        after.track("e5")
        val queued = QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet())
            .also { it.load() }.items().map { it.event.event }
        assertEquals(listOf("e0", "e1", "e2", "e3", "e4", "e5"), queued)
    }

    @Test
    fun sentEventsAreGoneAfterARestart() = runBlocking {
        val storage = Counting()
        engine(storage, transport = accepting).run {
            repeat(150) { track("sent_$it") }
            flush()
        }
        engine(storage).run { track("later") }
        val queued = QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet())
            .also { it.load() }.items().map { it.event.event }
        assertEquals(listOf("later"), queued)
    }

    /** A record cut short by a power cut loses that record, and nothing before or after it. */
    @Test
    fun aRecordCutShortLosesOnlyItself() = runBlocking {
        val storage = Counting()
        engine(storage).run { repeat(3) { track("before_$it") } }
        storage.log.setLength(storage.log.length - 40)
        val log = Quiet()
        val after = engine(storage, log)
        after.track("after")
        val queued = QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet())
            .also { it.load() }.items().map { it.event.event }
        assertEquals(listOf("before_0", "before_1", "after"), queued)
        assertTrue(log.warnings.any { "damaged" in it }, log.warnings.toString())
    }

    private fun reloaded(storage: Storage) =
        QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet()).also { it.load() }.items().map { it.event.event }

    /** A write that fails leaves the log behind the queue, until a later rewrite puts it right. */
    @Test
    fun aFailedWriteIsPutRightLater() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        e.track("first")
        storage.failNext = 1
        e.track("lost_to_a_full_disk")
        repeat(100) { e.track("later_$it") }
        val queued = reloaded(storage)
        assertEquals(listOf("first", "lost_to_a_full_disk") + List(100) { "later_$it" }, queued)
    }

    /** A full disk is not hit with the whole queue on every event: a rewrite is retried now and then. */
    @Test
    fun aFullDiskIsRetriedNowAndThen() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        repeat(1_000) { e.track("before_$it") }
        storage.rewrites = 0
        storage.failNext = Int.MAX_VALUE
        repeat(1_000) { e.track("disk_full_$it") }
        // After 1, 2, 4 … 64 commits, then every 100.
        println("full disk: ${storage.rewrites} rewrites tried for 1,000 events")
        assertTrue(storage.rewrites <= 20, "${storage.rewrites} rewrites tried for 1,000 events")
    }

    /** What a process killed mid-save leaves: it is the call that is lost, never the state undone. */
    private class Killed : Error("killed")

    @Test
    fun killedBetweenStateAndQueueASignOutStaysSignedOut() = runBlocking {
        val storage = object : Counting() {
            var killAppend = false
            override fun appendLog(text: String) {
                if (killAppend) throw Killed()
                super.appendLog(text)
            }
        }
        val before = engine(storage)
        before.identify("user_1")
        before.track("purchase")
        val leaving = before.anonymousId()
        storage.killAppend = true
        runCatching { before.reset() }
        storage.killAppend = false

        // The sign-out's identify was lost with the process, but not the sign-out: the next start
        // reports the device signed out, under the new anonymous id, which moves the token.
        val after = engine(storage)
        assertEquals(null, after.userId(), "the person who signed out is back")
        assertTrue(after.anonymousId() != leaving)
        after.start()
        val identify = QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet())
            .also { it.load() }.items().last().event
        assertEquals("identify", identify.type)
        assertEquals(null, identify.user_id)
        assertEquals(after.anonymousId(), identify.anonymous_id)

        // And what user_1 did still goes in requests of its own (contract §9), though the mark on the
        // lost sign-out went with it.
        val transport = Recording()
        engine(storage, transport = transport).flush()
        val theirs = transport.requests.filter { request -> request.any { it.user == "user_1" } }
        assertTrue(theirs.isNotEmpty())
        for (request in theirs) assertTrue(request.all { it.user == "user_1" }, request.toString())
    }

    /** A state that cannot be saved is not undone by a log written ahead of it. */
    @Test
    fun aStateThatCannotBeSavedHoldsTheLogBackToo() = runBlocking {
        val storage = object : Counting() {
            var failState = false
            override fun saveState(value: String) {
                if (failState) throw IOException("ENOSPC")
                super.saveState(value)
            }
        }
        val before = engine(storage)
        before.identify("user_1")
        before.track("purchase")
        val leaving = before.anonymousId()
        storage.failState = true
        before.reset()

        // Restarted now: both files as they were before the sign-out, together — the call is lost,
        // but nothing on disk says the sign-out happened while the state says it did not.
        val restarted = engine(storage)
        assertEquals("user_1", restarted.userId())
        val onDisk = QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet()).also { it.load() }.items()
        assertTrue(onDisk.all { it.event.anonymous_id == leaving }, "the sign-out's identify reached the log ahead of the state")

        // The disk recovers in the same run: the next call saves both, signed out.
        storage.failState = false
        before.track("later")
        val after = engine(storage)
        assertEquals(null, after.userId())
        assertTrue(after.anonymousId() != leaving)
        assertEquals(listOf("identify", "purchase", "identify", "later"), QueueLog(storage, kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet()).also { it.load() }.items().map { it.event.event ?: it.event.type })
    }

    /** One write that fails, once: the next event's write repairs the log. */
    @Test
    fun aPassingFailureIsRepairedByTheNextEvent() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        e.track("first")
        storage.failNext = 1
        e.track("lost_for_a_moment")
        e.track("third")
        assertEquals(listOf("first", "lost_for_a_moment", "third"), reloaded(storage))
    }

    /**
     * A disk that has been failing for a while, so the next rewrite is many events away: an opt-out
     * is written at once all the same, and what it cleared cannot come back.
     */
    @Test
    fun anOptOutIsWrittenAtOnceEvenWhileWritesAreHeldBack() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        e.track("saved")
        storage.failNext = 5
        repeat(20) { e.track("held_back_$it") }
        e.optOut()
        e.optIn()
        e.track("after_opt_in")
        assertEquals(listOf(null, "after_opt_in"), reloaded(storage))
    }

    /** An opt-out the disk refused, then an opt-in in the same run: what came before stays gone. */
    @Test
    fun optingBackInDoesNotBringBackWhatAnOptOutCleared() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        repeat(3) { e.track("before_$it") }
        storage.failNext = 1
        e.optOut()
        e.optIn()
        e.track("after_opt_in")
        assertEquals(listOf(null, "after_opt_in"), reloaded(storage))
    }

    /** Opted out, nothing is kept — even when the clear could not be saved at the time. */
    @Test
    fun anOptOutTheDiskRefusedIsClearedAtTheNextStart() = runBlocking {
        val storage = Counting()
        val e = engine(storage)
        repeat(3) { e.track("before_$it") }
        storage.failNext = 1
        e.optOut()
        assertEquals(listOf("before_0", "before_1", "before_2"), reloaded(storage))
        engine(storage)
        assertEquals(emptyList(), reloaded(storage))
    }

    @Test
    fun onDiskTheSameAsInMemory() = runBlocking {
        val directory = Files.createTempDirectory("harkstar").toFile()
        try {
            engine(FileStorage(directory), transport = accepting).run {
                repeat(130) { track("sent_$it") }
                flush()
                track("kept_1")
                track("kept_2")
            }
            val queued = QueueLog(FileStorage(directory), kotlinx.serialization.json.Json { ignoreUnknownKeys = true }, Quiet())
                .also { it.load() }.items().map { it.event.event }
            assertEquals(listOf("kept_1", "kept_2"), queued)
            assertEquals(setOf("state.json", "queue.log"), directory.list()!!.toSet())
        } finally {
            directory.deleteRecursively()
        }
    }
}
