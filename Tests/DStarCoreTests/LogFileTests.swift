import Foundation
import Testing
@testable import AppCore

@Suite struct LogFileTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rl-log-\(UUID().uuidString)", isDirectory: true)
    }

    private func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    private func read(_ dir: URL, _ day: String) -> String {
        (try? String(contentsOf: dir.appendingPathComponent(LogFile.fileName(day: day)), encoding: .utf8)) ?? ""
    }

    @Test func writesADayFileAndAppendsAcrossSessions() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = LogFile(directory: dir)
        a.write("Linked to P25 TG 10", at: date("2026-12-17 09:30"))
        a.write("two\nlines", at: date("2026-12-17 09:31"))
        a.flush()
        let b = LogFile(directory: dir)
        b.write("second session", at: date("2026-12-17 10:00"))
        b.flush()
        let text = read(dir, "2026-12-17")
        #expect(text.contains("2026-12-17 09:30:00.000  Linked to P25 TG 10\n"))
        #expect(text.contains("two\n    lines\n"))
        #expect(text.hasSuffix("2026-12-17 10:00:00.000  second session\n"))
    }

    @Test func rollsOverAtMidnightAndKeepsAWeek() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for day in ["2026-12-01", "2026-12-10", "2026-12-11", "2026-12-12"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(LogFile.fileName(day: day)).path, contents: Data("old\n".utf8))
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("notes.txt").path, contents: nil)
        let log = LogFile(directory: dir, keepDays: 7)
        log.write("late", at: date("2026-12-16 23:59"))
        log.write("early", at: date("2026-12-17 00:01"))
        log.flush()
        #expect(read(dir, "2026-12-16").contains("late"))
        #expect(read(dir, "2026-12-17").contains("early"))
        #expect(!read(dir, "2026-12-17").contains("late"))
        // 17 Dec keeps 11–17 Dec.
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(names == ["notes.txt", "ReflectorLink-2026-12-11.log", "ReflectorLink-2026-12-12.log",
                          "ReflectorLink-2026-12-16.log", "ReflectorLink-2026-12-17.log"])
    }

    @Test func stopsAtTheSizeCap() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = LogFile(directory: dir, maxBytes: 200)
        for i in 0..<20 { log.write("packet \(i) 00 11 22 33 44 55", at: date("2026-12-17 12:00")) }
        log.flush()
        let text = read(dir, "2026-12-17")
        #expect(text.utf8.count < 400)
        #expect(text.contains("nothing more is written to it today"))
        #expect(!text.contains("packet 19"))
        // A new day starts a new file.
        log.write("next day", at: date("2026-12-18 00:00"))
        log.flush()
        #expect(read(dir, "2026-12-18").contains("next day"))
    }

    @Test func defaultFolderPerOS() {
        let p = LogFile.defaultDirectory.path
        #if os(macOS)
        #expect(p.hasSuffix("Library/Logs/ReflectorLink"))
        #elseif os(Linux)
        #expect(p.hasSuffix("ReflectorLink/logs"))
        #else
        #expect(p.hasSuffix("ReflectorLink/Logs"))
        #endif
    }
}
