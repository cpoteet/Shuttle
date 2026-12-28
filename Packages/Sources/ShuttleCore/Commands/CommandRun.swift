import Foundation
import Observation

// See docs/notes/implementation-notes.md#commands-from-a-reply
/// A command from a reply that the user ran.
@MainActor @Observable
public final class CommandRun {
    public enum State: Equatable, Sendable {
        case running
        case exited(Int32)
        case stopped
        case notStarted
    }

    public let command: String
    public let folder: URL
    public let log: URL
    public let startedAt = Date()
    public private(set) var endedAt: Date?
    public private(set) var state = State.running
    public private(set) var isStopping = false

    @ObservationIgnored private let process = Process()
    /// The process group, which the shell leads.
    @ObservationIgnored private(set) var group: pid_t?

    private static let script = #"exec >>"$1" 2>&1; eval "set --; $2""#
    private static let killDelay = Duration.seconds(2)

    init(command: String, folder: URL, log: URL) {
        self.command = command
        self.folder = folder
        self.log = log
        start()
    }

    public var isRunning: Bool { state == .running }

    /// The run as a row of Activity, for the views both share.
    public var task: TaskItem {
        let status: TaskStatus = switch state {
        case .running: .running
        case .exited(0): .completed
        case .exited, .notStarted: .failed
        case .stopped: .stopped
        }
        return TaskItem(id: log.lastPathComponent, kind: .command, description: command, status: status,
                        startedAt: startedAt, endedAt: endedAt, output: .log(log))
    }

    public func stop() {
        guard isRunning, !isStopping, process.isRunning else { return }
        isStopping = true
        hangUp()
        Task {
            await groupEnds(within: Self.killDelay)
            kill()
            await groupEnds(within: Self.killDelay)
            isStopping = false
            end(.stopped)
        }
    }

    private func groupEnds(within limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while hasProcesses, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: - Signals

    var hasProcesses: Bool {
        guard isRunning, let group else { return false }
        return Darwin.kill(-group, 0) == 0
    }

    func hangUp() { signal(SIGHUP) }
    func kill() { signal(SIGKILL) }

    private func start() {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-il", "-o", "interactivecomments", "-c", Self.script, "zsh", log.path, command]
        process.currentDirectoryURL = folder
        process.environment = Self.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let status = process.terminationReason == .exit ? process.terminationStatus
                : 128 + process.terminationStatus
            Task { @MainActor in self?.end(.exited(status)) }
        }
        do {
            try Data().write(to: log)
            try process.run()
            group = process.processIdentifier
        } catch {
            try? Data("\(error.localizedDescription)\n\(folder.path)\n".utf8).write(to: log)
            end(.notStarted)
        }
    }

    /// An app opened from Finder has no character set, where Terminal gives UTF-8.
    private static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if ["LANG", "LC_ALL", "LC_CTYPE"].allSatisfy({ environment[$0] == nil }) { environment["LC_CTYPE"] = "UTF-8" }
        return environment
    }

    private func end(_ state: State) {
        guard isRunning, !isStopping else { return }
        endedAt = Date()
        self.state = state
    }

    private func signal(_ signal: Int32) {
        guard isRunning, let group else { return }
        Darwin.kill(-group, signal)
    }
}

extension CommandRun: Equatable {
    public nonisolated static func == (lhs: CommandRun, rhs: CommandRun) -> Bool { lhs === rhs }
}
