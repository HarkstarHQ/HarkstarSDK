package com.harkstar.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.zip.GZIPOutputStream

/**
 * The network, through the JDK's own `HttpURLConnection` — on Android too, so the library brings no
 * HTTP client of its own to conflict with an app's.
 */
internal class UrlConnectionTransport(private val now: () -> Long = System::currentTimeMillis) : Transport {
    // The blocking request runs here, outside the caller's scope: a request that will not stop — a
    // DNS lookup has no timeout of its own — is abandoned, not waited for.
    private val requests = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long): Answer {
        val connection = try {
            URL(url).openConnection() as HttpURLConnection
        } catch (e: Exception) {
            return Answer(null, null, null)
        }
        // The connection's own timeouts bound each step, not the whole request: a server sending one
        // byte at a time never trips them. This bounds the whole of it.
        val request = requests.async { exchange(connection, apiKey, body, gzip, timeoutMillis) }
        return withTimeoutOrNull(timeoutMillis) { request.await() } ?: run {
            connection.disconnect()
            Answer(null, null, null)
        }
    }

    private fun exchange(connection: HttpURLConnection, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long): Answer =
        try {
            connection.requestMethod = "POST"
            // A redirect is not Harkstar answering; followed, a login page's 200 would delete events.
            connection.instanceFollowRedirects = false
            connection.connectTimeout = timeoutMillis.toInt()
            connection.readTimeout = timeoutMillis.toInt()
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer ${apiKey.trim()}")
            connection.setRequestProperty("Content-Type", "application/json")
            val payload = if (gzip) gzipped(body) else body
            if (gzip) connection.setRequestProperty("Content-Encoding", "gzip")
            connection.setFixedLengthStreamingMode(payload.size)
            connection.outputStream.use { it.write(payload) }

            val status = connection.responseCode
            // Read to the end and closed, not disconnected, so the connection can be kept for the next.
            val stream = if (status >= 400) connection.errorStream else connection.inputStream
            val text = stream?.use { it.readBytes().decodeToString() }
            Answer(status, retryAfter(connection.getHeaderField("Retry-After")), text)
        } catch (e: Exception) {
            // Any failure — no network, a timeout, a header the platform refuses — is no answer.
            connection.disconnect()
            Answer(null, null, null)
        }

    /** `Retry-After` as seconds, or as an HTTP date. */
    private fun retryAfter(value: String?): Long? {
        val text = value?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        text.toLongOrNull()?.let { return it }
        return try {
            val format = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss zzz", Locale.US)
            format.timeZone = TimeZone.getTimeZone("GMT")
            val at = format.parse(text)?.time ?: return null
            ((at - now()) / 1000).takeIf { it > 0 }
        } catch (e: Exception) {
            null
        }
    }

    private fun gzipped(bytes: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        GZIPOutputStream(out).use { it.write(bytes) }
        return out.toByteArray()
    }
}
