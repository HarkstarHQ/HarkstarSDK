package com.harkstar.sdk

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlin.math.max

/**
 * The queue, kept on disk as a log: each queued event is one line added to the end, and each removal
 * — a confirmed batch, events too old to send, the oldest dropped from a full queue — one more line.
 * So queueing an event costs one small write however long the queue is, where rewriting the whole
 * queue would cost megabytes per event on a phone that has been offline for days.
 *
 * Lines that no longer describe a queued event pile up, and once they outnumber the queue the log is
 * rewritten with only what is queued: a cost spread over many events, not paid by each.
 *
 * A record starts with a line break rather than ending with one, so a record cut short by a crash or
 * a power cut is followed by a clean line, and only that one record is lost; reading skips it.
 *
 * Changes are kept in memory until [commit], which the engine calls after saving its state — so the
 * state is always on disk first, and when it cannot be saved the log is not written either ([discard]).
 * A process killed between the two loses the call's addition to the queue rather than undoing its
 * change to the state: a sign-out stays signed out (the next start's identify reports the device),
 * and an open is not counted twice, though its report may be lost.
 *
 * Not thread-safe: the engine calls it with its state lock held.
 */
internal class QueueLog(private val storage: Storage, private val json: Json, private val log: Log) {
    @Serializable
    private class Record(val add: Queued? = null, val remove: List<String>? = null)

    // Keyed by message id, in the order queued.
    private val events = LinkedHashMap<String, Queued>()

    // Records in the log that no longer describe a queued event.
    private var garbage = 0

    // What the next commit adds to the log.
    private val pending = StringBuilder()

    // The next commit rewrites the log whole: too much garbage, a clear, or a damaged log.
    private var rewrite = false

    // A write failed, so the log may not match the queue. Rewriting it is tried again at the next
    // commit, then after 2, 4, 8 … and at most every 100 while it keeps failing: a passing hiccup
    // costs one event's worth, and a full disk is not hit with the whole queue on every event.
    private var damaged = false
    private var failures = 0
    private var commitsUntilRetry = 0

    private var warned = false

    val size: Int get() = events.size

    fun isEmpty(): Boolean = events.isEmpty()

    /** What is queued, oldest first. */
    fun items(): List<Queued> = events.values.toList()

    fun ids(): Set<String> = events.keys.toHashSet()

    /** The message ids of the [count] oldest events. */
    fun oldest(count: Int): List<String> = events.keys.take(count)

    /** Reads the log written by an earlier run, a line at a time. */
    fun load() {
        var records = 0
        var unreadable = 0
        try {
            storage.readLog { line ->
                if (line.isBlank()) return@readLog
                records++
                val record = try {
                    json.decodeFromString(Record.serializer(), line)
                } catch (e: Exception) {
                    unreadable++
                    return@readLog
                }
                record.add?.let { events[it.event.message_id] = it }
                record.remove?.forEach { events.remove(it) }
            }
        } catch (e: Exception) {
            // Unreadable now, and so at the next start too: replaced at the first commit.
            events.clear()
            rewrite = true
            log.warn("could not read the queue, starting with it empty: $e")
            return
        }
        garbage = records - events.size
        if (unreadable > 0) {
            log.warn("skipped $unreadable damaged ${if (unreadable == 1) "entry" else "entries"} in the queue")
            rewrite = true
        }
    }

    fun add(queued: Queued) {
        events[queued.event.message_id] = queued
        record(Record(add = queued))
    }

    /** Removes the events with these message ids; ids not queued are ignored. */
    fun remove(ids: Collection<String>) {
        val removed = ids.filter { events.remove(it) != null }
        if (removed.isEmpty()) return
        // The removed events' own lines, and the line saying so.
        garbage += removed.size + 1
        if (garbage > max(events.size, MIN_GARBAGE)) rewrite = true else record(Record(remove = removed))
    }

    fun clear() {
        events.clear()
        rewrite = true
        // An empty log costs nothing to write: tried at once, even on a disk that has been failing,
        // so that what was cleared cannot come back.
        commitsUntilRetry = 0
    }

    /**
     * Forgets what changed since the last commit, without writing it: the engine could not save its
     * state, and a log written ahead of the state could undo it. The next commit rewrites the log
     * from memory.
     */
    fun discard() {
        pending.setLength(0)
        rewrite = true
    }

    private fun record(record: Record) {
        if (!rewrite) pending.append('\n').append(json.encodeToString(Record.serializer(), record))
    }

    /** Writes what changed since the last commit. */
    fun commit() {
        if (damaged) {
            pending.setLength(0)
            if (--commitsUntilRetry > 0) return
            rewrite = true
        }
        try {
            if (rewrite) {
                storage.replaceLog(events.values.joinToString("") { "\n" + json.encodeToString(Record.serializer(), Record(add = it)) })
                garbage = 0
            } else if (pending.isNotEmpty()) {
                storage.appendLog(pending.toString())
            } else {
                return
            }
            rewrite = false
            damaged = false
            failures = 0
            warned = false
        } catch (e: Exception) {
            damaged = true
            failures++
            commitsUntilRetry = if (failures >= 8) RETRY_EVERY else 1 shl (failures - 1)
            warn("could not save the queue, carrying on in memory: $e")
        } finally {
            pending.setLength(0)
        }
    }

    // A full disk is reported once, not on every event.
    private fun warn(message: String) {
        if (!warned) log.warn(message)
        warned = true
    }

    private companion object {
        // A short queue is not rewritten for every send: some garbage is allowed regardless.
        const val MIN_GARBAGE = 100

        // While writes keep failing, the most commits that pass before the log is rewritten again.
        const val RETRY_EVERY = 100
    }
}
