import Foundation
import Synchronization

public protocol ShellRunner: Sendable {
    func run(_ script: String) async throws -> String
}

public enum ShellRunnerError: Error, Equatable, Sendable {
    case timedOut
    case failed(status: Int32)
}

/// `/bin/zsh -ilc`, so the shell's init files (nvm, asdf, Homebrew) have set up PATH.
public struct LoginShell: ShellRunner {
    private let executable: String
    private let timeout: TimeInterval
    private let exitGrace: DispatchTimeInterval

    /// `executable` is overridable so tests can use a harmless shell.
    public init(executable: String = "/bin/zsh", timeout: TimeInterval = 5) {
        self.init(executable: executable, timeout: timeout, exitGrace: .milliseconds(200))
    }

    // See docs/notes/implementation-notes.md#login-shell-timeouts
    init(executable: String, timeout: TimeInterval, exitGrace: DispatchTimeInterval) {
        self.executable = executable
        self.timeout = timeout
        self.exitGrace = exitGrace
    }

    public func run(_ script: String) async throws -> String {
        let executable = self.executable
        let timeout = self.timeout
        let exitGrace = self.exitGrace
        return try await withCheckedThrowingContinuation { continuation in
            let gate = Gate(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                Self.start(executable: executable, script: script, timeout: timeout,
                           exitGrace: exitGrace, gate: gate)
            }
        }
    }

    // See docs/notes/implementation-notes.md#login-shell-timeouts
    private static func start(executable: String, script: String, timeout: TimeInterval,
                              exitGrace: DispatchTimeInterval, gate: Gate) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-ilc", script]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let reader = pipe.fileHandleForReading
        let output = OutputBuffer()

        // Drained while the shell runs, so a shell writing more than the pipe holds never blocks.
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                output.endOfFile.signal()
            } else {
                output.append(chunk)
            }
        }

        // Set before run(), so an exit can never be missed.
        process.terminationHandler = { process in
            let status = process.terminationStatus
            output.markExited()
            DispatchQueue.global(qos: .userInitiated).async {
                // EOF normally follows at once, and only after the last chunk.
                _ = output.endOfFile.wait(timeout: .now() + exitGrace)
                reader.readabilityHandler = nil
                gate.finish(status == 0
                    ? .success(output.text)
                    : .failure(ShellRunnerError.failed(status: status)))
            }
        }

        do { try process.run() } catch {
            reader.readabilityHandler = nil
            gate.finish(.failure(error))
            return
        }

        // After a normal finish this fires as a no-op: the gate is already taken.
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            // The shell already exited: its grace wait finishes the caller with the output.
            guard !output.hasExited else { return }
            guard gate.finish(.failure(ShellRunnerError.timedOut)) else { return }
            reader.readabilityHandler = nil
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

private final class OutputBuffer: Sendable {
    private let data = Mutex(Data())
    private let exited = Mutex(false)
    let endOfFile = DispatchSemaphore(value: 0)

    func append(_ chunk: Data) { data.withLock { $0.append(chunk) } }
    var text: String { data.withLock { String(decoding: $0, as: UTF8.self) } }
    func markExited() { exited.withLock { $0 = true } }
    var hasExited: Bool { exited.withLock { $0 } }
}

/// Resumes its continuation exactly once; later `finish` calls are ignored.
private final class Gate: Sendable {
    private let continuation: Mutex<CheckedContinuation<String, any Error>?>

    init(_ continuation: CheckedContinuation<String, any Error>) { self.continuation = Mutex(continuation) }

    @discardableResult
    func finish(_ result: Result<String, any Error>) -> Bool {
        let taken = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        guard let taken else { return false }
        taken.resume(with: result)
        return true
    }
}
