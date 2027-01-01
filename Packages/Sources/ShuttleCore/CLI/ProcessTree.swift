import Foundation

// See docs/notes/implementation-notes.md#process-group-on-quit
/// A launched process and what it started.
struct ProcessTree: Sendable {
    private let pid: pid_t
    private let leadsGroup: Bool

    /// Right after the launch, while the process is surely there.
    init(_ process: Process) {
        pid = process.processIdentifier
        leadsGroup = pid > 0 && getpgid(pid) == pid
    }

    func signal(_ signal: Int32) {
        guard pid > 0 else { return }
        kill(leadsGroup ? -pid : pid, signal)
    }

    var isGone: Bool { pid <= 0 || kill(leadsGroup ? -pid : pid, 0) != 0 }
}
