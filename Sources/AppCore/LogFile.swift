import Foundation

/// The Log tab, kept on disk: one file a day ("ReflectorLink-2026-12-17.log"), the last week kept. Writes happen on
/// a background queue; a day's file stops growing at 50 MB (a long packet trace) with a note saying so.
package final class LogFile: @unchecked Sendable {
    /// ~/Library/Logs/ReflectorLink (macOS), $XDG_STATE_HOME/ReflectorLink/logs (Linux, default ~/.local/state),
    /// %LOCALAPPDATA%\ReflectorLink\Logs (Windows).
    package static var defaultDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        #if os(macOS)
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ReflectorLink", isDirectory: true)
        #elseif os(Windows)
        let base = env["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ReflectorLink/Logs", isDirectory: true)
        #else
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state", isDirectory: true)
        return base.appendingPathComponent("ReflectorLink/logs", isDirectory: true)
        #endif
    }

    package static let keepDays = 7
    package static let maxBytes: UInt64 = 50 * 1024 * 1024

    package let directory: URL
    private let maxBytes: UInt64
    private let keepDays: Int
    private let queue = DispatchQueue(label: "ReflectorLink.logfile")
    private var handle: FileHandle?
    private var day = ""
    private var bytes: UInt64 = 0
    private var full = false
    private let dayFormat = LogFile.formatter("yyyy-MM-dd")
    private let lineFormat = LogFile.formatter("yyyy-MM-dd HH:mm:ss.SSS")

    package init(directory: URL = LogFile.defaultDirectory, maxBytes: UInt64 = LogFile.maxBytes, keepDays: Int = LogFile.keepDays) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.keepDays = keepDays
    }

    deinit { try? handle?.close() }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    package static func fileName(day: String) -> String { "ReflectorLink-\(day).log" }

    /// Today's file (it may not exist until something is logged).
    package var currentFile: URL {
        directory.appendingPathComponent(LogFile.fileName(day: queue.sync { dayFormat.string(from: Date()) }))
    }

    package func write(_ text: String, at date: Date = Date()) {
        queue.async { [self] in append(text, date) }
    }

    /// Waits for queued writes (tests, quitting).
    package func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private func append(_ text: String, _ date: Date) {
        let d = dayFormat.string(from: date)
        if d != day || handle == nil { open(day: d) }
        guard let handle, !full else { return }
        var line = "\(lineFormat.string(from: date))  \(text.replacingOccurrences(of: "\n", with: "\n    "))\n"
        if bytes + UInt64(line.utf8.count) > maxBytes {
            line = "\(lineFormat.string(from: date))  Log file reached \(maxBytes / 1024 / 1024) MB; nothing more is written to it today.\n"
            full = true
        }
        let data = Data(line.utf8)
        do {
            try handle.write(contentsOf: data)
            bytes += UInt64(data.count)
        } catch {
            try? handle.close()
            self.handle = nil
        }
    }

    private func open(day d: String) {
        try? handle?.close()
        handle = nil
        day = d
        full = false
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(LogFile.fileName(day: d))
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        bytes = (try? h.seekToEnd()) ?? 0
        full = bytes >= maxBytes
        handle = h
        prune(today: d)
    }

    /// Deletes our day files older than `keepDays` (file names sort by date).
    private func prune(today: String) {
        guard let todayDate = dayFormat.date(from: today),
              let cutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: -(keepDays - 1), to: todayDate) else { return }
        let oldest = LogFile.fileName(day: dayFormat.string(from: cutoff))
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix("ReflectorLink-") && name.hasSuffix(".log") && name.count == oldest.count && name < oldest {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// "ReflectorLink 1.1.0 (macOS 26.2) started" for the top of each session.
    package static var sessionBanner: String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { " \($0)" } ?? ""
        #if os(macOS)
        let os = "macOS"
        #elseif os(Windows)
        let os = "Windows"
        #else
        let os = "Linux"
        #endif
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "ReflectorLink\(version) started (\(os) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion))"
    }
}
