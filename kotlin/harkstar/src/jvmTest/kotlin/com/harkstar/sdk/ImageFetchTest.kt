package com.harkstar.sdk

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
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
        server.executor = java.util.concurrent.Executors.newCachedThreadPool()
        server.start()
    }

    @AfterTest
    fun stop() = server.stop(0)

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
        assertTrue(tookMs < 2_000, "took $tookMs ms")
    }

    @Test
    fun `nothing listening is no picture, quickly`() {
        val port = server.address.port
        server.stop(0)
        assertNull(ImageFetch.bytes("http://127.0.0.1:$port/picture.jpg", timeoutMs = 1_000, allowHttp = true))
    }
}
