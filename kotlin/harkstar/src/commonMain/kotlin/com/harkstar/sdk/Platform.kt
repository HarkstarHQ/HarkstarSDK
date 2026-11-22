package com.harkstar.sdk

/**
 * What a platform supplies to the library: the network, the disk, the clock, randomness and what the
 * device is. The contract's logic is in [Engine] and never touches a platform API directly, which is
 * what lets the conformance scenarios drive it on any machine with a clock they control.
 *
 * All internal: an app sees only its platform's facade, so none of this is public API to keep stable.
 */
internal interface Transport {
    /**
     * Posts [body] — JSON — to [url], gzip-compressed when [gzip] is set, with the key as a bearer
     * token. Does not follow redirects. Returns [Answer.status] `null` when no answer arrived within
     * [timeoutMillis], or the request could not be made at all. Never throws.
     */
    suspend fun post(url: String, apiKey: String, body: ByteArray, gzip: Boolean, timeoutMillis: Long): Answer
}

internal class Answer(val status: Int?, val retryAfterSeconds: Long?, val body: String?)

/**
 * The library's store, kept somewhere that survives the app being killed and is excluded from
 * backups: a small state, replaced whole when it changes, and the queue's log, added to at the end
 * (see [QueueLog]). Each method may throw; the engine carries on in memory if one does.
 */
internal interface Storage {
    fun loadState(): String?

    /** Replaces the state — all of it, or none of it, whatever happens mid-write. */
    fun saveState(value: String)

    /** Hands over the log a line at a time; nothing, if there is none. */
    fun readLog(line: (String) -> Unit)

    /** Adds to the end of the log. */
    fun appendLog(text: String)

    /** Replaces the log — all of it, or none of it, whatever happens mid-write. */
    fun replaceLog(text: String)
}

internal interface Clock {
    fun nowMillis(): Long
}

internal interface Ids {
    fun uuid(): String
}

/** Between 0 (inclusive) and 1 (exclusive). */
internal interface Randomness {
    fun nextDouble(): Double
}

internal interface Log {
    /** What `debug` asks for: what is sent, and the ordinary course of things. */
    fun debug(message: String)

    /** Something the app's developer needs to know about, whether or not `debug` is on. */
    fun warn(message: String)
}

/**
 * What every event's context says about the device — contract §4.3. Read for each event, so a phone
 * that changes its time zone or language while the app is running reports the new one.
 */
internal interface Device {
    val platform: String
    val appVersion: String
    val osVersion: String
    val model: String
    val locale: String
    val timezone: String
}

/** A device whose details never change: the conformance driver's. */
internal class FixedDevice(
    override val platform: String,
    override val appVersion: String,
    override val osVersion: String,
    override val model: String,
    override val locale: String,
    override val timezone: String,
) : Device

/**
 * The time as ISO-8601 in UTC, always with milliseconds, so every timestamp has the same shape:
 * `2026-11-10T08:00:00.000Z`. Computed by hand rather than with `java.time`, which Android has only
 * from API 26.
 */
internal fun isoTimestamp(millis: Long): String {
    val days = floorDiv(millis, 86_400_000L)
    val ofDay = millis - days * 86_400_000L
    // Days since 1970-01-01 to a civil date: Howard Hinnant's civil_from_days.
    val z = days + 719_468
    val era = floorDiv(z, 146_097)
    val doe = z - era * 146_097
    val yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    val doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    val mp = (5 * doy + 2) / 153
    val day = doy - (153 * mp + 2) / 5 + 1
    val month = if (mp < 10) mp + 3 else mp - 9
    val year = yoe + era * 400 + if (month <= 2) 1 else 0

    val hour = ofDay / 3_600_000
    val minute = ofDay / 60_000 % 60
    val second = ofDay / 1000 % 60
    val milli = ofDay % 1000
    return "${pad(year, 4)}-${pad(month, 2)}-${pad(day, 2)}T${pad(hour, 2)}:${pad(minute, 2)}:${pad(second, 2)}.${pad(milli, 3)}Z"
}

private fun floorDiv(a: Long, b: Long): Long {
    val q = a / b
    return if (a % b != 0L && (a < 0) != (b < 0)) q - 1 else q
}

private fun pad(value: Long, width: Int): String = value.toString().padStart(width, '0')

/** Unicode code points: a character outside the Basic Multilingual Plane is one, not two. */
internal fun codePointCount(text: String): Int {
    var count = 0
    var i = 0
    while (i < text.length) {
        if (text[i].isHighSurrogate() && i + 1 < text.length && text[i + 1].isLowSurrogate()) i++
        count++
        i++
    }
    return count
}
