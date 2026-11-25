package com.harkstar.sdk

import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Fetches a notification's image: https only, a megabyte at most, and **five seconds in all** —
 * connecting, the answer's headers, any redirect and the body together. Anything else — a slow or
 * missing image, one too large, a URL that is not https — is `null`, and the notification is shown
 * without it rather than not at all.
 *
 * Called on Firebase's thread for messages ([HarkstarMessagingService]), which handles one message
 * at a time: a fetch held up holds up every notification after it. So the fetch runs on a thread of
 * its own and is waited for with a deadline, as Firebase waits for its own image download; per-read
 * timeouts alone restart with every byte, and a server trickling its headers would never trip them.
 *
 * Stricter than Firebase's own download in one way: Firebase fetches `http://` too, where an app
 * allows cleartext. Here an `http://` image is left out, and the notification shown without it.
 *
 * Not filtered by address: an image on a private network is fetched, as Firebase would fetch it in
 * the background. Nothing fetched is ever sent anywhere — it is only drawn.
 */
internal object ImageFetch {
    const val MAX_BYTES: Int = 1024 * 1024
    const val TIMEOUT_MS: Int = 5_000
    const val MAX_REDIRECTS: Int = 3

    // Daemon threads, made as needed and gone when idle: nothing here keeps a process alive.
    private val executor: ExecutorService = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "harkstar-image").apply { isDaemon = true }
    }

    fun bytes(
        url: String?,
        maxBytes: Int = MAX_BYTES,
        timeoutMs: Int = TIMEOUT_MS,
        // Tests only: the local server they fetch from speaks plain HTTP. No caller in the library
        // passes it.
        allowHttp: Boolean = false,
    ): ByteArray? {
        if (url.isNullOrBlank()) return null
        val current = AtomicReference<HttpURLConnection?>()
        val deadline = System.nanoTime() + timeoutMs * 1_000_000L
        val task: Future<ByteArray?> = try {
            executor.submit<ByteArray?> { fetch(url, maxBytes, timeoutMs, allowHttp, deadline, current) }
        } catch (e: Exception) {
            return null
        }
        return try {
            task.get(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            // Out of time, or failed: stop it where it is. Disconnecting unblocks a read in progress.
            task.cancel(true)
            current.get()?.disconnect()
            null
        }
    }

    private fun fetch(
        url: String,
        maxBytes: Int,
        timeoutMs: Int,
        allowHttp: Boolean,
        deadline: Long,
        current: AtomicReference<HttpURLConnection?>,
    ): ByteArray? {
        var next = url
        // Redirects are followed by hand, a few at most, and each must be https as the first was.
        repeat(MAX_REDIRECTS + 1) {
            val parsed = acceptable(next, allowHttp) ?: return null
            val connection = parsed.openConnection() as? HttpURLConnection ?: return null
            current.set(connection)
            try {
                connection.connectTimeout = timeoutMs
                connection.readTimeout = timeoutMs
                connection.instanceFollowRedirects = false
                when (connection.responseCode) {
                    in 200..299 -> {
                        if (connection.contentLengthLong > maxBytes) return null
                        return read(connection, maxBytes, deadline)
                    }
                    in 300..399 -> {
                        val location = connection.getHeaderField("Location") ?: return null
                        next = URL(parsed, location).toString()
                    }
                    else -> return null
                }
            } catch (e: Exception) {
                return null
            } catch (e: OutOfMemoryError) {
                // A megabyte that could not be held: shown without it, rather than taking the app down.
                return null
            } finally {
                connection.disconnect()
            }
        }
        return null
    }

    private fun acceptable(url: String, allowHttp: Boolean): URL? {
        val parsed = try {
            URL(url)
        } catch (e: Exception) {
            return null
        }
        val schemes = if (allowHttp) setOf("https", "http") else setOf("https")
        return parsed.takeIf { it.protocol.lowercase() in schemes }
    }

    // Read in full, but never past `maxBytes` — a server's Content-Length can be absent or wrong.
    private fun read(connection: HttpURLConnection, maxBytes: Int, deadline: Long): ByteArray? {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        connection.inputStream.use { input ->
            while (true) {
                if (System.nanoTime() > deadline) return null
                val n = input.read(buffer)
                if (n < 0) break
                if (out.size() + n > maxBytes) return null
                out.write(buffer, 0, n)
            }
        }
        return out.toByteArray().takeIf { it.isNotEmpty() }
    }
}
