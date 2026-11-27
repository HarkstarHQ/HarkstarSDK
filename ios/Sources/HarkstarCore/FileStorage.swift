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
    private var excluded = false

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
        do {
            return try String(contentsOf: state, encoding: .utf8)
        } catch {
            throw Self.locked(error) ? StorageUnavailable(error) : error
        }
    }

    /// Whether a read failed because the system has the file locked — data protection, before the
    /// phone is first unlocked after a restart — rather than because anything is wrong with it.
    static func locked(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return locked(underlying) }
        return false
    }

    package func saveState(_ value: String) throws { try replace(state, value) }

    // A line at a time: a long queue's log is megabytes, never held whole as one string.
    package func readLog(_ line: (String) -> Void) throws {
        guard files.fileExists(atPath: log.path) else { return }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: log)
        } catch {
            throw Self.locked(error) ? StorageUnavailable(error) : error
        }
        defer { try? handle.close() }
        var buffer = Data()
        while true {
            // The throwing reads and writes: the older ones raise an Objective-C exception on a disk
            // error, which nothing in Swift can catch, and which would crash the app.
            let read: Data?
            do {
                read = try handle.read(upToCount: 64 * 1024)
            } catch {
                // Locked partway through — an app whose files lock with the screen — is still locked,
                // not damage: read as such, nothing is emptied.
                throw Self.locked(error) ? StorageUnavailable(error) : error
            }
            guard let chunk = read, !chunk.isEmpty else { break }
            buffer.append(chunk)
            // Every whole line in the buffer, then what is left kept for the next chunk — moved once
            // per chunk, not once per line.
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                line(String(decoding: buffer[start ..< newline], as: UTF8.self))
                start = buffer.index(after: newline)
            }
            buffer = Data(buffer[start...])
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

    /// Creates the directory the first time it is needed, and excludes it from backups. The exclusion
    /// is tried until it holds, but never stands in the way of saving: a store that is backed up is
    /// better than no store at all.
    private func prepare() throws {
        if excluded { return }
        if !files.fileExists(atPath: directory.path) {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var url = directory
        if (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true {
            excluded = true
            return
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        excluded = (try? url.setResourceValues(values)) != nil
    }
}
