package com.harkstar.sdk

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.IOException
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** What the conformance scenarios cannot reach: the facade's queue, and failures of the platform. */
class EngineTest {
    private open class Memory(var state: String? = null, log: String = "") : Storage {
        val log = StringBuilder(log)
        override fun loadState() = state
        override fun saveState(value: String) {
            state = value
        }
        override fun readLog(line: (String) -> Unit) = log.split('\n').forEach(line)
        override fun appendLog(text: String) {
            log.append(text)
        }
        override fun replaceLog(text: String) {
            log.setLength(0)
            log.append(text)
        }
    }

    /** Answers every request with 202, after a while: the network. */
    private class SlowServer(private val wait: Long = 200) : Transport {
        val events = mutableListOf<JsonObject>()
        val requests = mutableListOf<List<JsonObject>>()
        override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long): Answer {
            delay(wait)
            // The engine hands over plain JSON; compressing it is the transport's job.
            val text = body.decodeToString()
            val batch = Json.parseToJsonElement(text).jsonObject["batch"]!!.jsonArray.map { it.jsonObject }
            events += batch
            requests += batch
            return Answer(202, null, "{}")
        }
    }

    private class Logged : Log {
        val warnings = mutableListOf<String>()
        override fun debug(message: String) = Unit
        override fun warn(message: String) {
            warnings += message
        }
    }

    private fun engine(transport: Transport, storage: Storage = Memory(), log: Log = Logged(), startOptedOut: Boolean = false) = Engine(
        config = Configuration(apiKey = "pk_live_test", endpoint = "http://unused", startOptedOut = startOptedOut),
        device = FixedDevice("android", "1.0.0", "14", "Pixel 8", "en-US", "Asia/Dhaka"),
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

    private val JsonObject.name get() = (this["event"] ?: this["type"])!!.jsonPrimitive.content
    private val JsonObject.user get() = this["user_id"]?.jsonPrimitive?.content
    private val JsonObject.anonymous get() = this["anonymous_id"]!!.jsonPrimitive.content

    /** The facade's queue, on a serial dispatcher as the facade runs it. */
    @OptIn(ExperimentalCoroutinesApi::class)
    private fun calls(e: Engine?, waiting: Int = 100): Pair<CallQueue, CoroutineScope> {
        val queue = CallQueue(waiting, Logged())
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
        if (e != null) scope.launch { queue.run(e) }
        return queue to scope
    }

    /**
     * With each flush waiting on the network, a call made after `reset()` must not run against the
     * state from before it.
     */
    @Test
    fun aCallAfterResetSeesThePersonGone() = runBlocking {
        val server = SlowServer()
        val e = engine(server)
        val (queue, _) = calls(e)
        e.identify("alice")
        listOf<suspend Engine.() -> Unit>(
            { track("alice_event") },
            { reset() },
            { track("after_reset") },
            { identify("bob") },
            { track("bob_purchase") },
        ).forEach { call -> queue.submit { it.call() } }
        withTimeout(10_000) {
            while (server.events.none { it.name == "bob_purchase" }) delay(50)
        }
        delay(500)

        val byName = server.events.associateBy { it.name.takeIf { n -> n != "identify" } ?: "${it.name}:${it.user}:${it.anonymous}" }
        assertEquals("alice", byName["alice_event"]!!.user)
        assertNull(byName["after_reset"]!!.user)
        assertEquals("bob", byName["bob_purchase"]!!.user)
        // Alice's id, then the one reset made — which Bob signs in on. No second reset for Bob.
        val anonymousIds = server.events.map { it.anonymous }.distinct()
        assertEquals(2, anonymousIds.size, server.events.joinToString("\n"))
        assertEquals(byName["after_reset"]!!.anonymous, byName["bob_purchase"]!!.anonymous)
    }

    /** Contract §9: whichever flush sends them, the leaving person's events go in requests of their own. */
    @Test
    fun theLeavingPersonsEventsGoInRequestsOfTheirOwnEvenMidFlush() = runBlocking {
        val server = SlowServer()
        val e = engine(server)
        val (queue, _) = calls(e)
        listOf<suspend Engine.() -> Unit>(
            { identify("alice") }, // its flush is still out while the rest happens
            { track("alice_1") },
            { track("alice_2") },
            { reset() },
            { track("anonymous_1") },
            { identify("bob") },
            { track("bob_1") },
        ).forEach { call -> queue.submit { it.call() } }
        withTimeout(10_000) {
            while (server.events.none { it.name == "bob_1" }) delay(50)
        }
        delay(500)
        // Whatever Alice did is sent with nothing that came after she signed out. (Anonymous events
        // and the sign-in that follows them may share a request: that is an ordinary sign-in.)
        val aliceRequests = server.requests.filter { request -> request.any { it.user == "alice" } }
        assertTrue(aliceRequests.isNotEmpty())
        for (request in aliceRequests) {
            assertTrue(request.all { it.user == "alice" }, request.joinToString { "${it.name}:${it.user}" })
        }
    }

    /** Calls made before the engine exists run first, in order, ahead of every call made after. */
    @Test
    fun callsMadeBeforeStartingRunInOrder() = runBlocking {
        val server = SlowServer()
        val e = engine(server)
        val (queue, scope) = calls(null)
        queue.submit { it.identify("alice") }
        queue.submit { it.track("alice_event") }
        queue.submit { it.reset() }
        scope.launch { queue.run(e) }
        queue.submit { it.track("after_reset") }
        queue.submit { it.identify("bob") }
        queue.submit { it.track("bob_purchase") }
        queue.submit { it.flush() }
        withTimeout(10_000) {
            while (server.events.none { it.name == "bob_purchase" }) delay(50)
        }
        val byName = server.events.filter { it.name != "identify" }.associateBy { it.name }
        assertEquals("alice", byName["alice_event"]!!.user)
        assertNull(byName["after_reset"]!!.user)
        assertEquals("bob", byName["bob_purchase"]!!.user)
    }

    /** Contract §7: `anonymousId` answers in call order — after a `reset()` before it, the new id. */
    @Test
    fun theAnonymousIdIsAskedInOrder() = runBlocking {
        val e = engine(SlowServer(0))
        val (queue, _) = calls(null)
        val answers = mutableListOf<String>()
        queue.submit { answers += it.anonymousId() }
        queue.submit { it.identify("alice") }
        queue.submit { answers += it.anonymousId() }
        queue.submit { it.reset() }
        queue.submit { answers += it.anonymousId() }
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
        scope.launch { queue.run(e) }
        withTimeout(10_000) { while (answers.size < 3) delay(20) }
        // Signing in keeps the install's id; signing out makes a new one.
        assertEquals(answers[0], answers[1])
        assertNotEquals(answers[1], answers[2])
    }

    @Test
    fun aCallThatFailsDoesNotStopTheOnesAfterIt() = runBlocking {
        val server = SlowServer(0)
        val e = engine(server)
        val (queue, _) = calls(e)
        queue.submit { error("boom") }
        queue.submit { it.track("after") }
        queue.submit { it.flush() }
        withTimeout(10_000) {
            while (server.events.none { it.name == "after" }) delay(20)
        }
    }

    @Test
    fun aNumberJsonCannotHoldIsSentAsNull() = runBlocking {
        val server = SlowServer(0)
        val e = engine(server)
        e.track("ratio", mapOf("nan" to Double.NaN, "inf" to Float.POSITIVE_INFINITY, "ok" to 1.5))
        e.flush()
        val properties = server.events.single { it.name == "ratio" }["properties"]!!.jsonObject
        assertEquals(JsonNull, properties["nan"])
        assertEquals(JsonNull, properties["inf"])
        assertEquals("1.5", properties["ok"]!!.jsonPrimitive.content)
    }

    @Test
    fun aFullDiskIsLoggedOnceAndEventsAreStillSent() = runBlocking {
        val server = SlowServer(0)
        val log = Logged()
        val e = engine(
            server,
            object : Memory() {
                override fun saveState(value: String) = throw IOException("ENOSPC (No space left on device)")
                override fun appendLog(text: String) = throw IOException("ENOSPC (No space left on device)")
                override fun replaceLog(text: String) = throw IOException("ENOSPC (No space left on device)")
            },
            log,
        )
        repeat(3) { e.track("offline_$it") }
        e.flush()
        assertEquals(listOf("offline_0", "offline_1", "offline_2"), server.events.map { it.name })
        // Once, not once per event. (The state cannot be saved, so the queue is not written either.)
        assertEquals(1, log.warnings.count { "could not save" in it }, log.warnings.toString())
    }

    /**
     * An app that switches startOptedOut on in an update, for someone who never chose: what the last
     * version queued is discarded unsent, and nothing new is queued, until optIn.
     */
    @Test
    fun switchingStartOptedOutOnDiscardsWhatWasQueued() = runBlocking {
        val disk = Memory()
        val offline = object : Transport {
            override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long) =
                Answer(null, null, null)
        }
        engine(offline, disk).apply {
            start()
            track("queued_offline")
        }
        val server = SlowServer(0)
        engine(server, disk, startOptedOut = true).apply {
            start()
            track("while_out")
            flush()
        }
        assertEquals(emptyList(), server.events.map { it.name })
        engine(server, disk, startOptedOut = true).apply {
            start()
            optIn()
            track("after")
            flush()
        }
        assertEquals(listOf("identify", "after"), server.events.map { it.name })
    }

    /** A store saved before choices were recorded as in or out: an opt-out in it still holds. */
    @Test
    fun anOptOutSavedBeforeOptedInExistedStillHolds() = runBlocking {
        val server = SlowServer(0)
        engine(server, Memory("{\"anonymousId\": \"a\", \"optedOut\": true}")).apply {
            start()
            track("while_out")
            flush()
        }
        assertEquals(emptyList(), server.events.map { it.name })
    }

    @Test
    fun anUnreadableStoreStartsAfreshAndSaysSo() = runBlocking {
        val log = Logged()
        val broken = engine(SlowServer(0), Memory("{\"anonymousId\": \"a\", \"sessionId\": [tru"), log)
        assertTrue(broken.anonymousId().isNotEmpty())
        assertTrue(log.warnings.any { "starting afresh" in it }, log.warnings.toString())

        val failing = engine(
            SlowServer(0),
            object : Memory() {
                override fun loadState(): String = throw IOException("EIO")
                override fun readLog(line: (String) -> Unit) = throw IOException("EIO")
            },
            Logged(),
        )
        assertTrue(failing.anonymousId().isNotEmpty())
    }

    @Test
    fun timestampsMatchJavaTime() {
        val iso = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)
        val random = Random(7)
        val samples = listOf(0L, -1L, 951_782_400_000L, 1_794_297_600_000L, 4_107_542_399_999L) +
            List(20_000) { random.nextLong(-2_208_988_800_000L, 4_102_444_800_000L) }
        for (millis in samples) assertEquals(iso.format(Instant.ofEpochMilli(millis)), isoTimestamp(millis), "at $millis")
    }

    // — the transport —

    @Test
    fun aKeyThePlatformRefusesAsAHeaderIsNoAnswerNotACrash() = runBlocking {
        val answer = UrlConnectionTransport().post("http://127.0.0.1:9/v1/ingest", "pk_live\nx", "{}".toByteArray(), false, 1000)
        assertNull(answer.status)
    }

    @Test
    fun aServerThatNeverAnswersIsNoAnswerWithinTheTimeout() = runBlocking {
        ServerSocket(0).use { silent ->
            // Accepts, reads nothing, says nothing.
            Thread { runCatching { silent.accept() } }.apply { isDaemon = true }.start()
            val started = System.currentTimeMillis()
            val answer = UrlConnectionTransport().post("http://127.0.0.1:${silent.localPort}/v1/ingest", "pk_live_x", "{}".toByteArray(), false, 500)
            assertNull(answer.status)
            assertTrue(System.currentTimeMillis() - started < 3000)
        }
    }

    @Test
    fun retryAfterAsAnHttpDate() = runBlocking {
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        val now = 1_794_297_600_000L
        server.createContext("/v1/ingest") { exchange ->
            exchange.responseHeaders.add("Retry-After", "Tue, 10 Nov 2026 08:02:00 GMT")
            exchange.sendResponseHeaders(503, -1)
            exchange.close()
        }
        server.start()
        try {
            val answer = UrlConnectionTransport(now = { now })
                .post("http://127.0.0.1:${server.address.port}/v1/ingest", "pk_live_x", "{}".toByteArray(), false, 5000)
            assertEquals(503, answer.status)
            assertEquals(120L, answer.retryAfterSeconds)
        } finally {
            server.stop(0)
        }
    }
}
