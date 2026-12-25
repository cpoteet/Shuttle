import Darwin
import Foundation

// See docs/notes/implementation-notes.md#a-session-that-runs-elsewhere
struct ClaudeRunningSessions: Sendable {
    /// Holds a `<pid>.json` for each process of the CLI, whichever app started it.
    let root: URL

    private struct Entry: Decodable {
        let pid: pid_t
        let sessionId: String
        /// In milliseconds.
        let startedAt: Double?
    }

    /// nil when the folder can't be read.
    func hasProcess(for sessionID: String) -> Bool? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return nil
        }
        return files.contains { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return false }
            return entry.sessionId == sessionID && Self.isRunning(entry)
        }
    }

    private static func isRunning(_ entry: Entry) -> Bool {
        guard entry.pid > 0, kill(entry.pid, 0) == 0 || errno == EPERM else { return false }
        guard let noted = entry.startedAt, let started = startTime(of: entry.pid) else { return true }
        // A process that began after the note has only taken over the number.
        return started <= noted / 1000 + 5
    }

    private static func startTime(of pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return TimeInterval(info.pbi_start_tvsec)
    }
}
