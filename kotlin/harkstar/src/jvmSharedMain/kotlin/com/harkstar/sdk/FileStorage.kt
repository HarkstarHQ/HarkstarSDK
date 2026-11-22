package com.harkstar.sdk

import java.io.File
import java.io.FileOutputStream

/**
 * The library's store, as two files in [directory]: `state.json`, replaced whole when the state
 * changes, and `queue.log`, the queue's log (see [QueueLog]), added to at the end.
 *
 * A replacement is written to a temporary file, synced to the disk, and renamed over the old one — so
 * a crash or a power cut mid-write leaves the previous version, never an empty or half-written file.
 * An addition to the log is not synced: one cut short is skipped when the log is read, and a process
 * being killed — the common case — loses nothing, because what was written is the system's by then.
 */
internal class FileStorage(private val directory: File) : Storage {
    private val state = File(directory, "state.json")
    private val log = File(directory, "queue.log")

    override fun loadState(): String? = read(state)

    override fun saveState(value: String) = replace(state, value)

    // A line at a time: a long queue's log is megabytes, never held whole as one string.
    override fun readLog(line: (String) -> Unit) {
        if (log.exists()) log.bufferedReader().useLines { lines -> lines.forEach(line) }
    }

    override fun appendLog(text: String) {
        directory.mkdirs()
        FileOutputStream(log, true).use { it.write(text.encodeToByteArray()) }
    }

    override fun replaceLog(text: String) = replace(log, text)

    private fun read(file: File): String? = file.takeIf { it.exists() }?.readText()

    private fun replace(file: File, value: String) {
        directory.mkdirs()
        val temporary = File(directory, "${file.name}.tmp")
        FileOutputStream(temporary).use { out ->
            out.write(value.encodeToByteArray())
            out.fd.sync()
        }
        if (!temporary.renameTo(file)) {
            file.delete()
            if (!temporary.renameTo(file)) throw java.io.IOException("could not replace $file")
        }
    }
}
