package com.harkstar.sdk

import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * Fetches a notification's image, within the limits Firebase keeps when it shows one itself in the
 * background: a few seconds, and a megabyte. Anything else — a slow or missing image, one too large,
 * a URL that is not https — is `null`, and the notification is shown without it rather than not at
 * all.
 *
 * Runs on Firebase's own background thread, in [HarkstarMessagingService], so it may block.
 */
internal object ImageFetch {
    const val MAX_BYTES: Int = 1024 * 1024
    const val TIMEOUT_MS: Int = 5_000

    fun bytes(
        url: String?,
        maxBytes: Int = MAX_BYTES,
        timeoutMs: Int = TIMEOUT_MS,
        // Tests only: the local server they fetch from speaks plain HTTP.
        allowHttp: Boolean = false,
    ): ByteArray? {
        if (url.isNullOrBlank()) return null
        val parsed = try {
            URL(url)
        } catch (e: Exception) {
            return null
        }
        val schemes = if (allowHttp) setOf("https", "http") else setOf("https")
        if (parsed.protocol.lowercase() !in schemes) return null

        val connection = try {
            parsed.openConnection() as? HttpURLConnection ?: return null
        } catch (e: Exception) {
            return null
        }
        return try {
            // HttpURLConnection never follows a redirect to another protocol, so https stays https.
            connection.connectTimeout = timeoutMs
            connection.readTimeout = timeoutMs
            connection.instanceFollowRedirects = true
            if (connection.responseCode !in 200..299) return null
            val declared = connection.contentLengthLong
            if (declared > maxBytes) return null
            read(connection, maxBytes, timeoutMs)
        } catch (e: Exception) {
            null
        } finally {
            connection.disconnect()
        }
    }

    // Read in full, but never past `maxBytes` — a server's Content-Length can be absent or wrong —
    // and never longer than `timeoutMs` in all: the read timeout alone restarts with every byte, so a
    // server trickling one byte a second would otherwise hold the thread for minutes.
    private fun read(connection: HttpURLConnection, maxBytes: Int, timeoutMs: Int): ByteArray? {
        val deadline = System.nanoTime() + timeoutMs * 1_000_000L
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
