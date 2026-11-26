import Foundation

/// The library's store, as two files in one directory: `state.json`, replaced whole when the state
/// changes, and `queue.log`, the queue's log (see `QueueLog`), added to at the end.
///
/// The directory is excluded from backups — iCloud, and moving to a new phone (contract §10): restored
/// onto a second phone, two phones would share one device record, and its push token would flip
/// between them. It is not `UserDefaults`, which cannot be excluded, nor the Keychain, which outlives
/// an uninstall while the rest does not.
///
/// A replacement is written to a temporary file and moved over the old one atomically — so a crash or
/// a power cut mid-write leaves the previous version, never a half-written file. An addition to the
/// log is not synced: one cut short is skipped when the log is read.
package final class FileStorage: Storage {
    private let directory: URL
    private let state: URL
    private let log: URL
    private let files = FileManager.default

    package init(directory: URL) {
        self.directory = directory
        state = directory.appendingPathComponent("state.json")
        log = directory.appendingPathComponent("queue.log")
    }

    /// `Library/Application Support/harkstar`, in the app's own container.
    package static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("harkstar", isDirectory: true)
    }

    package func loadState() throws -> String? {
        guard files.fileExists(atPath: state.path) else { return nil }
        return try String(contentsOf: state, encoding: .utf8)
    }

    package func saveState(_ value: String) throws { try replace(state, value) }

    // A line at a time: a long queue's log is megabytes, never held whole as one string.
    package func readLog(_ line: (String) -> Void) throws {
        guard files.fileExists(atPath: log.path) else { return }
        let handle = try FileHandle(forReadingFrom: log)
        defer { try? handle.close() }
        var buffer = Data()
        while true {
            // The throwing reads and writes: the older ones raise an Objective-C exception on a disk
            // error, which nothing in Swift can catch, and which would crash the app.
            guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                line(String(decoding: buffer[buffer.startIndex ..< newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex ... newline)
            }
        }
        if !buffer.isEmpty { line(String(decoding: buffer, as: UTF8.self)) }
    }

    package func appendLog(_ text: String) throws {
        try prepare()
        guard let data = text.data(using: .utf8) else { return }
        if !files.fileExists(atPath: log.path) {
            try data.write(to: log)
            return
        }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    package func replaceLog(_ text: String) throws { try replace(log, text) }

    private func replace(_ file: URL, _ value: String) throws {
        try prepare()
        // Written whole beside it, then swapped in: never half a file.
        try Data(value.utf8).write(to: file, options: .atomic)
    }

    /// Creates the directory, excluded from backups, the first time it is needed.
    private func prepare() throws {
        if files.fileExists(atPath: directory.path) { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
