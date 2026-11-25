package com.harkstar.sdk

import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Fetches a notification's image and makes it into a picture: https only, a megabyte at most, and
 * **five seconds in all** — connecting, the answer's headers, any redirect, the body and decoding it
 * together. Anything else — a slow or missing image, one too large, a URL that is not https — is
 * `null`, and the notification is shown without it rather than not at all.
 *
 * Called on Firebase's thread for messages ([HarkstarMessagingService]), which handles one message
 * at a time: a fetch held up holds up every notification after it. So the work runs on a thread of
 * its own and is waited for with a deadline, as Firebase waits for its own image download; per-read
 * timeouts alone restart with every byte, and a server trickling its headers would never trip them.
 * Past the deadline the connection is cut, and the worker stops at its next step.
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
    const val MAX_WORKERS: Int = 4

    // A few daemon threads at most, made as needed and gone when idle. With all of them busy — a
    // burst of notifications whose images hang — another fetch is not started at all: its
    // notification is shown without the picture, rather than piling up threads behind a bad host.
    private val executor = ThreadPoolExecutor(0, MAX_WORKERS, 60, TimeUnit.SECONDS, SynchronousQueue()) { runnable ->
        Thread(runnable, "harkstar-image").apply { isDaemon = true }
    }

    /** The image's bytes, made into what [decode] makes of them — within the deadline, or `null`. */
    fun <T : Any> fetch(
        url: String?,
        maxBytes: Int = MAX_BYTES,
        timeoutMs: Int = TIMEOUT_MS,
        // Tests only: the local server they fetch from speaks plain HTTP. No caller in the library
        // passes it.
        allowHttp: Boolean = false,
        decode: (ByteArray) -> T?,
    ): T? {
        if (url.isNullOrBlank()) return null
        val attempt = Attempt(System.nanoTime() + timeoutMs * 1_000_000L)
        val task: Future<T?> = try {
            executor.submit<T?> {
                val bytes = download(url, maxBytes, allowHttp, attempt) ?: return@submit null
                if (attempt.over()) null else decode(bytes)
            }
        } catch (e: RejectedExecutionException) {
            return null
        }
        return try {
            task.get(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
        } catch (e: InterruptedException) {
            // Firebase's thread was interrupted while waiting: give up, and leave it interrupted.
            attempt.cancel()
            task.cancel(true)
            Thread.currentThread().interrupt()
            null
        } catch (e: Exception) {
            // Out of time, or failed: stop it where it is. Disconnecting unblocks a read in progress.
            attempt.cancel()
            task.cancel(true)
            null
        }
    }

    /** The image's bytes, within the deadline — `null` otherwise. */
    fun bytes(url: String?, maxBytes: Int = MAX_BYTES, timeoutMs: Int = TIMEOUT_MS, allowHttp: Boolean = false): ByteArray? =
        fetch(url, maxBytes, timeoutMs, allowHttp) { it }

    /**
     * One fetch's deadline, and its connection, shared between the waiting thread and the worker.
     * Under its lock, so a connection opened as the deadline passes is either cut by [cancel] or
     * never used: the worker sees the cancellation when it hands the connection over.
     */
    private class Attempt(val deadline: Long) {
        private var cancelled = false
        private var connection: HttpURLConnection? = null

        fun over(): Boolean = synchronized(this) { cancelled } || System.nanoTime() > deadline

        fun remainingMs(): Int = ((deadline - System.nanoTime()) / 1_000_000L).coerceAtLeast(0L).toInt()

        /** Takes [next] as the connection in use; false if the fetch was already given up on. */
        fun use(next: HttpURLConnection): Boolean = synchronized(this) {
            if (cancelled) return false
            connection = next
            true
        }

        fun cancel() {
            val open = synchronized(this) {
                cancelled = true
                connection
            }
            open?.disconnect()
        }
    }

    private fun download(url: String, maxBytes: Int, allowHttp: Boolean, attempt: Attempt): ByteArray? {
        var next = url
        // Redirects are followed by hand, a few at most, and each must be https as the first was.
        repeat(MAX_REDIRECTS + 1) {
            if (attempt.over()) return null
            val parsed = acceptable(next, allowHttp) ?: return null
            val connection = try {
                parsed.openConnection() as? HttpURLConnection ?: return null
            } catch (e: Exception) {
                return null
            }
            if (!attempt.use(connection)) return null
            try {
                // What is left of the deadline, so no single step can outlast it.
                val remaining = attempt.remainingMs().takeIf { it > 0 } ?: return null
                connection.connectTimeout = remaining
                connection.readTimeout = remaining
                connection.instanceFollowRedirects = false
                when (connection.responseCode) {
                    in 200..299 -> {
                        if (connection.contentLengthLong > maxBytes) return null
                        return read(connection, maxBytes, attempt)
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
    private fun read(connection: HttpURLConnection, maxBytes: Int, attempt: Attempt): ByteArray? {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        connection.inputStream.use { input ->
            while (true) {
                if (attempt.over()) return null
                val n = input.read(buffer)
                if (n < 0) break
                if (out.size() + n > maxBytes) return null
                out.write(buffer, 0, n)
            }
        }
        return out.toByteArray().takeIf { it.isNotEmpty() }
    }
}
