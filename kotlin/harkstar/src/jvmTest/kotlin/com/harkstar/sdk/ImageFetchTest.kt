package com.harkstar.sdk

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.net.ServerSocket
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * A notification's image, fetched when the app is open and the library shows the notification
 * itself. Seen on staging, 2026-11-26: the same campaign showed its picture with the app in the
 * background — Firebase drew it — and none with the app open, because the library dropped it.
 *
 * The refusals are the load-bearing tests: whatever goes wrong, the answer is `null`, and the
 * notification is shown as text — never held up for long, never not shown.
 */
class ImageFetchTest {
    private lateinit var server: HttpServer
    private lateinit var serverThreads: java.util.concurrent.ExecutorService
    private val picture = ByteArray(40_000) { (it % 251).toByte() }

    @BeforeTest
    fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/picture.jpg") { exchange ->
            exchange.sendResponseHeaders(200, picture.size.toLong())
            exchange.responseBody.use { it.write(picture) }
        }
        server.createContext("/missing.jpg") { exchange ->
            exchange.sendResponseHeaders(404, -1)
            exchange.close()
        }
        // No Content-Length, and more than the limit: only counting what arrives catches it.
        server.createContext("/endless.jpg") { exchange ->
            exchange.sendResponseHeaders(200, 0)
            exchange.responseBody.use { out -> repeat(80) { out.write(ByteArray(16 * 1024)) } }
        }
        // One byte at a time, slowly: each read is quick, the whole is not.
        server.createContext("/trickle.jpg") { exchange ->
            exchange.sendResponseHeaders(200, 0)
            try {
                exchange.responseBody.use { out ->
                    repeat(30) {
                        out.write(1)
                        out.flush()
                        Thread.sleep(100)
                    }
                }
            } catch (e: Exception) {
                // The client gave up, as it should.
            }
        }
        // Redirects: /hop/N goes to /hop/N-1, and /hop/0 to the picture; `slow` waits before each.
        server.createContext("/hop/") { exchange ->
            val n = exchange.requestURI.path.removePrefix("/hop/").toInt()
            if (exchange.requestURI.query == "slow") Thread.sleep(600)
            val next = if (n == 0) "/picture.jpg" else "/hop/${n - 1}?${exchange.requestURI.query ?: ""}"
            exchange.responseHeaders.add("Location", next)
            exchange.sendResponseHeaders(302, -1)
            exchange.close()
        }
        // Answers nothing for ten seconds: a host that hangs.
        server.createContext("/hang.jpg") { exchange ->
            try {
                Thread.sleep(10_000)
                exchange.sendResponseHeaders(404, -1)
            } catch (e: Exception) {
                // Stopped with the server.
            } finally {
                exchange.close()
            }
        }
        server.createContext("/to-file") { exchange ->
            exchange.responseHeaders.add("Location", "file:///etc/passwd")
            exchange.sendResponseHeaders(302, -1)
            exchange.close()
        }
        serverThreads = java.util.concurrent.Executors.newCachedThreadPool { runnable ->
            Thread(runnable).apply { isDaemon = true }
        }
        server.executor = serverThreads
        server.start()
    }

    @AfterTest
    fun stop() {
        server.stop(0)
        serverThreads.shutdownNow()
    }

    private fun url(path: String) = "http://127.0.0.1:${server.address.port}$path"

    @Test
    fun `an image is fetched whole`() {
        assertContentEquals(picture, ImageFetch.bytes(url("/picture.jpg"), allowHttp = true))
    }

    @Test
    fun `only https, unless a test says otherwise`() {
        assertNull(ImageFetch.bytes(url("/picture.jpg")))
        for (other in listOf("file:///etc/passwd", "ftp://example.com/a.jpg", "javascript:alert(1)")) {
            assertNull(ImageFetch.bytes(other, allowHttp = true), other)
        }
    }

    @Test
    fun `no image, a blank one or not a URL is no picture`() {
        assertNull(ImageFetch.bytes(null))
        assertNull(ImageFetch.bytes(""))
        assertNull(ImageFetch.bytes("not a url", allowHttp = true))
    }

    @Test
    fun `a missing image is no picture`() {
        assertNull(ImageFetch.bytes(url("/missing.jpg"), allowHttp = true))
    }

    @Test
    fun `an image over the limit is refused, declared or not`() {
        assertNull(ImageFetch.bytes(url("/picture.jpg"), maxBytes = picture.size - 1, allowHttp = true))
        assertNull(ImageFetch.bytes(url("/endless.jpg"), allowHttp = true))
    }

    @Test
    fun `a server trickling bytes is given up on at the deadline, not after every byte`() {
        val started = System.nanoTime()
        assertNull(ImageFetch.bytes(url("/trickle.jpg"), timeoutMs = 1_000, allowHttp = true))
        val tookMs = (System.nanoTime() - started) / 1_000_000
        assertTrue(tookMs < 2_500, "took $tookMs ms")
    }

    @Test
    fun `nothing listening is no picture, quickly`() {
        val port = server.address.port
        server.stop(0)
        val tookMs = timed {
            assertNull(ImageFetch.bytes("http://127.0.0.1:$port/picture.jpg", timeoutMs = 1_000, allowHttp = true))
        }
        assertTrue(tookMs < 2_500, "took $tookMs ms")
    }

    // Found in review: the deadline covered the body only. A server trickling its *headers* reset the
    // read timeout with every byte, and held the thread Firebase shows every notification on.
    @Test
    fun `headers trickled a byte at a time are given up on at the deadline`() {
        val raw = ServerSocket(0)
        thread(isDaemon = true) {
            try {
                raw.accept().use { socket ->
                    val out = socket.getOutputStream()
                    for (byte in "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\n\r\n".toByteArray()) {
                        out.write(byte.toInt())
                        out.flush()
                        Thread.sleep(300)
                    }
                }
            } catch (e: Exception) {
                // The client gave up, as it should.
            }
        }
        val tookMs = try {
            timed {
                assertNull(ImageFetch.bytes("http://127.0.0.1:${raw.localPort}/x.jpg", timeoutMs = 1_000, allowHttp = true))
            }
        } finally {
            raw.close()
        }
        assertTrue(tookMs < 2_500, "took $tookMs ms")
    }

    @Test
    fun `a slow chain of redirects is given up on at the deadline, not per hop`() {
        val tookMs = timed {
            assertNull(ImageFetch.bytes(url("/hop/2?slow"), timeoutMs = 1_000, allowHttp = true))
        }
        assertTrue(tookMs < 2_500, "took $tookMs ms")
    }

    @Test
    fun `a few redirects are followed, too many are not`() {
        assertContentEquals(picture, ImageFetch.bytes(url("/hop/${ImageFetch.MAX_REDIRECTS - 1}"), allowHttp = true))
        assertNull(ImageFetch.bytes(url("/hop/${ImageFetch.MAX_REDIRECTS}"), allowHttp = true))
    }

    @Test
    fun `a redirect away from the web is not followed`() {
        assertNull(ImageFetch.bytes(url("/to-file"), allowHttp = true))
    }

    // Found in review: a burst of notifications whose images hang must not pile up threads behind
    // the host. With every worker busy, another fetch is not started: no picture, at once.
    @Test
    fun `with every worker held up, another fetch gives up at once`() {
        val held = (1..ImageFetch.MAX_WORKERS).map {
            thread(isDaemon = true) { ImageFetch.bytes(url("/hang.jpg"), timeoutMs = 3_000, allowHttp = true) }
        }
        Thread.sleep(300)
        val tookMs = timed { assertNull(ImageFetch.bytes(url("/picture.jpg"), allowHttp = true)) }
        assertTrue(tookMs < 500, "took $tookMs ms")
        held.forEach { it.join(5_000) }

        // Given up on at their deadline, they free their workers.
        Thread.sleep(200)
        assertContentEquals(picture, ImageFetch.bytes(url("/picture.jpg"), allowHttp = true))
    }

    @Test
    fun `decoding is inside the deadline too`() {
        val tookMs = timed {
            val made = ImageFetch.fetch(url("/picture.jpg"), timeoutMs = 1_000, allowHttp = true) { bytes ->
                Thread.sleep(3_000)
                bytes
            }
            assertNull(made)
        }
        assertTrue(tookMs < 2_500, "took $tookMs ms")
    }

    private fun timed(block: () -> Unit): Long {
        val started = System.nanoTime()
        block()
        return (System.nanoTime() - started) / 1_000_000
    }
}
