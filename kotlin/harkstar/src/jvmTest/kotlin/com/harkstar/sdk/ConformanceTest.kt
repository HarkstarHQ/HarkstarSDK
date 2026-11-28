package com.harkstar.sdk

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.io.File
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.fail

/**
 * The conformance scenarios (`conformance/scenarios`), run against [Engine] — the driver the
 * conformance README describes, in Kotlin.
 *
 * It starts the fake server, plays each scenario's steps on a clock it controls, and hands what the
 * server received to `conformance/runner/check.mjs`, the one place expectations are checked. Needs
 * Node 20 or later on the PATH.
 *
 *   ./gradlew :harkstar:jvmTest                                  every scenario
 *   ./gradlew :harkstar:jvmTest -Dharkstar.scenario=reset         those whose file name contains "reset"
 */
class ConformanceTest {
    private val conformance = File(System.getProperty("harkstar.conformance") ?: "../../conformance")
    private val json = Json { ignoreUnknownKeys = true }
    private val http = HttpClient.newHttpClient()

    /** Where every scenario starts on the library's clock: 2026-11-10T08:00:00.000Z. */
    private val start = 1_794_297_600_000L

    private val device = FixedDevice(
        platform = "android",
        appVersion = "3.1.0",
        osVersion = "18.1",
        model = "iPhone16,2",
        locale = "bn-BD",
        timezone = "Asia/Dhaka",
    )

    @Test
    fun scenarios() {
        val server = startServer()
        try {
            val filter = System.getProperty("harkstar.scenario") ?: ""
            val files = File(conformance, "scenarios").listFiles { f -> f.name.endsWith(".json") && filter in f.name }!!
                .sortedBy { it.name }
            val report = files.map { file -> file.name to run(json.parseToJsonElement(file.readText()).jsonObject, server.endpoint) }
            report.forEach { (name, failures) ->
                println(if (failures.isEmpty()) "  ok   $name" else "  FAIL $name\n" + failures.joinToString("\n") { "         $it" })
            }
            val failed = report.count { it.second.isNotEmpty() }
            println("\n${report.size - failed}/${report.size} scenarios passed")
            if (failed > 0) fail("$failed of ${report.size} scenarios failed")
        } finally {
            server.process.destroy()
        }
    }

    // — one scenario —

    private class VirtualClock(var t: Long) : Clock {
        override fun nowMillis(): Long = t
    }

    /** The disk, kept across a restart: a restart reads the queue back from the log. */
    private class MemoryStorage : Storage {
        var state: String? = null
        val log = StringBuilder()
        override fun loadState(): String? = state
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

    private fun run(scenario: JsonObject, endpoint: String): List<String> = runBlocking {
        control(endpoint, "POST", "/_control/reset")
        control(endpoint, "POST", "/_control/scenario", scenario["server"] ?: JsonObject(emptyMap()))

        val clock = VirtualClock(start)
        val disk = MemoryStorage()
        val failures = mutableListOf<String>()
        val base = scenario["config"]?.jsonObject ?: JsonObject(emptyMap())

        fun engine(overrides: JsonObject): Engine {
            val c = JsonObject(base + overrides)
            return Engine(
                config = Configuration(
                    apiKey = c["apiKey"]?.jsonPrimitive?.content ?: "pk_live_test_key",
                    endpoint = endpoint,
                    flushAt = c["flushAt"]?.jsonPrimitive?.int ?: 20,
                    flushIntervalSeconds = c["flushInterval"]?.jsonPrimitive?.int ?: 10,
                    maxQueueSize = c["maxQueueSize"]?.jsonPrimitive?.int ?: 10_000,
                    startOptedOut = c["startOptedOut"]?.jsonPrimitive?.booleanOrNull ?: false,
                ),
                device = device,
                library = "harkstar-android" to "0.0.0-test",
                transport = UrlConnectionTransport(),
                storage = disk,
                clock = clock,
                ids = object : Ids {
                    override fun uuid() = UUID.randomUUID().toString()
                },
                random = object : Randomness {
                    override fun nextDouble() = Random.nextDouble()
                },
                log = object : Log {
                    override fun debug(message: String) = Unit
                    override fun warn(message: String) = Unit
                },
            )
        }

        suspend fun requestCount() = control(endpoint, "GET", "/_control/requests").jsonArray.size

        var client: Engine? = null
        for ((i, step) in scenario["steps"]!!.jsonArray.withIndex()) {
            val obj = step.jsonObject
            val (name, arg) = obj.entries.first()
            try {
                when (name) {
                    "start" -> {
                        val expected = obj["expect_error"]?.jsonPrimitive?.content
                        try {
                            client = engine(arg.jsonObject)
                            client.start()
                            if (expected != null) failures += "step $i: expected start to fail with $expected"
                        } catch (e: SecretKeyException) {
                            if (expected != "secret_key") throw e
                        }
                    }
                    "restart" -> client = engine(arg.jsonObject).also { it.start() }
                    "launch_in_background" -> client = engine(arg.jsonObject).also { it.start(inBackground = true) }
                    "track" -> client!!.track(arg.str("event")!!, arg.map("properties"))
                    "track_many" -> {
                        val count = arg.jsonObject["count"]!!.jsonPrimitive.int
                        val event = arg.str("event") ?: "item"
                        repeat(count) { n -> client!!.track(event, arg.map("properties") + ("n" to n)) }
                    }
                    "screen" -> client!!.screen(arg.str("name")!!, arg.map("properties"))
                    "identify" -> {
                        val userId = arg.str("user_id")!!
                        val hash = arg.str("user_hash")?.let { if (it == "valid") hmac(userId) else it }
                        client!!.identify(userId, arg.map("traits"), hash)
                    }
                    "reset" -> client!!.reset()
                    "flush" -> client!!.flush()
                    "set_push_token" -> client!!.setPushToken(arg.jsonPrimitive.content)
                    "installation_id_registered" -> client!!.installationIdRegistered(arg.jsonPrimitive.content)
                    "notification_opened" -> client!!.handleNotificationOpened(
                        data = arg.jsonObject["data"]?.jsonObject?.mapValues { it.value.jsonPrimitive.content } ?: emptyMap(),
                        messageId = arg.str("message_id"),
                    )
                    "background" -> client!!.background()
                    "foreground" -> client!!.foreground()
                    "opt_out" -> client!!.optOut()
                    "opt_in" -> client!!.optIn()
                    "advance" -> repeat(arg.jsonPrimitive.int) {
                        clock.t += 1000
                        client!!.tick()
                    }
                    "expect_request_within" -> {
                        val before = requestCount()
                        var arrived = false
                        var s = 0
                        while (s < arg.jsonPrimitive.int && !arrived) {
                            clock.t += 1000
                            client!!.tick()
                            arrived = requestCount() > before
                            s++
                        }
                        if (!arrived) failures += "step $i: no request within ${arg.jsonPrimitive.int} seconds"
                    }
                    "assert_requests" -> {
                        val got = requestCount()
                        if (got != arg.jsonPrimitive.int) failures += "step $i: expected ${arg.jsonPrimitive.int} requests so far, got $got"
                    }
                    else -> failures += "step $i: unknown step $name"
                }
            } catch (e: Exception) {
                failures += "step $i ($name): $e"
            }
        }

        val input = buildJsonObject {
            put("scenario", scenario)
            put("requests", control(endpoint, "GET", "/_control/requests"))
            put("violations", control(endpoint, "GET", "/_control/violations"))
        }
        failures + check(input)
    }

    // — helpers —

    private fun JsonElement.str(key: String): String? = jsonObject[key]?.jsonPrimitive?.contentOrNull

    private fun JsonElement.map(key: String): Map<String, Any?> =
        (jsonObject[key] as? JsonObject)?.mapValues { (_, v) -> plain(v) } ?: emptyMap()

    private fun plain(value: JsonElement): Any? = when (value) {
        is JsonObject -> value.mapValues { plain(it.value) }
        is JsonArray -> value.map(::plain)
        is JsonPrimitive -> when {
            value.isString -> value.content
            value.booleanOrNull != null -> value.booleanOrNull
            value.longOrNull != null -> value.longOrNull
            else -> value.doubleOrNull
        }
    }

    /** The hash a tenant's server computes, under the fake server's test secret. */
    private fun hmac(userId: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec("0".repeat(64).toByteArray(), "HmacSHA256"))
        return mac.doFinal(userId.toByteArray()).joinToString("") { "%02x".format(it) }
    }

    private fun control(endpoint: String, method: String, path: String, body: JsonElement? = null): JsonElement {
        val request = HttpRequest.newBuilder(URI.create("$endpoint$path"))
            .header("content-type", "application/json")
            .method(method, body?.let { HttpRequest.BodyPublishers.ofString(it.toString()) } ?: HttpRequest.BodyPublishers.noBody())
            .build()
        return json.parseToJsonElement(http.send(request, HttpResponse.BodyHandlers.ofString()).body())
    }

    private fun check(input: JsonObject): List<String> {
        val process = ProcessBuilder("node", File(conformance, "runner/check.mjs").absolutePath)
            .redirectErrorStream(true)
            .start()
        process.outputStream.use { it.write(input.toString().toByteArray()) }
        val output = process.inputStream.bufferedReader().readText()
        process.waitFor()
        return runCatching { json.parseToJsonElement(output).jsonArray.map { it.jsonPrimitive.content } }
            .getOrElse { listOf("check.mjs failed: $output") }
    }

    private class Server(val process: Process, val endpoint: String)

    private fun startServer(): Server {
        val process = ProcessBuilder("node", File(conformance, "server/server.mjs").absolutePath, "--port", "0", "--host", "127.0.0.1")
            .redirectErrorStream(true)
            .start()
        val line = process.inputStream.bufferedReader().readLine() ?: error("the fake server did not start")
        val endpoint = Regex("http://[^\\s]+").find(line)?.value ?: error("unexpected fake server output: $line")
        return Server(process, endpoint)
    }
}
