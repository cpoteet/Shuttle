import Foundation
import Observation

// See docs/notes/implementation-notes.md#commands-from-a-reply
/// The last run of each command, by session and folder.
@MainActor @Observable
public final class CommandRuns {
    private struct Key: Hashable {
        let session: String
        let folder: URL
        let command: String
    }

    private static let quitGrace = 0.5

    private var runs: [Key: CommandRun] = [:]
    @ObservationIgnored private let logs: URL

    /// `logs` is emptied: what an earlier launch left there can't be shown any more.
    public init(logs: URL) {
        self.logs = logs
        try? FileManager.default.removeItem(at: logs)
    }

    public var runningCount: Int { runs.values.count(where: \.isRunning) }

    public func latest(_ command: String, in folder: URL, session: String) -> CommandRun? {
        runs[Key(session: session, folder: folder, command: command)]
    }

    /// The newest first.
    public func running(session: String) -> [CommandRun] {
        runs.filter { $0.key.session == session && $0.value.isRunning }.values.sorted { $0.startedAt > $1.startedAt }
    }

    /// The run already under way when there is one.
    @discardableResult
    public func run(_ command: String, in folder: URL, session: String) -> CommandRun {
        let key = Key(session: session, folder: folder, command: command)
        if let earlier = runs[key] {
            if earlier.isRunning { return earlier }
            try? FileManager.default.removeItem(at: earlier.log)
        }
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let run = CommandRun(command: command, folder: folder, log: logs.appending(path: "\(UUID().uuidString).log"))
        runs[key] = run
        return run
    }

    /// For a deleted session.
    public func discard(session: String) {
        for (key, run) in runs where key.session == session {
            run.stop()
            try? FileManager.default.removeItem(at: run.log)
            runs[key] = nil
        }
    }

    // See docs/notes/implementation-notes.md#quitting-the-app
    public func terminateAllNow() {
        for run in runs.values { run.hangUp() }
        let deadline = Date().addingTimeInterval(Self.quitGrace)
        while Date() < deadline, runs.values.contains(where: \.hasProcesses) { usleep(10_000) }
        for run in runs.values { run.kill() }
        try? FileManager.default.removeItem(at: logs)
    }
}
