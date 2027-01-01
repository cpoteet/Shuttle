import Foundation
import Synchronization

/// Runs a command that only answers a question.
public enum CLIProbe {
    public struct Answer: Sendable, Equatable {
        public let status: Int32
        public let output: Data
    }

    /// For the last of the output, which something the command left running may hold open.
    private static let exitGrace = DispatchTimeInterval.milliseconds(200)

    /// nil when it can't run or takes longer than `limit`.
    public static func run(_ command: CLICommand, limit: Duration = .seconds(5)) async -> Answer? {
        await withCheckedContinuation { continuation in
            let run = Run(continuation)
            DispatchQueue.global(qos: .userInitiated).async { start(command, limit: limit, run) }
        }
    }

    private static func start(_ command: CLICommand, limit: Duration, _ run: Run) {
        let process = Process()
        let stdout = Pipe()
        let reader = stdout.fileHandleForReading
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                run.endOfFile.signal()
            } else {
                run.append(chunk)
            }
        }
        process.terminationHandler = { process in
            let status = process.terminationStatus
            run.markExited()
            DispatchQueue.global(qos: .userInitiated).async {
                _ = run.endOfFile.wait(timeout: .now() + exitGrace)
                reader.readabilityHandler = nil
                run.finish(status: status)
            }
        }
        do { try process.run() } catch {
            reader.readabilityHandler = nil
            return run.giveUp()
        }
        let tree = ProcessTree(process)
        Task {
            try? await Task.sleep(for: limit)
            guard !run.hasExited else { return }
            run.giveUp()
            reader.readabilityHandler = nil
            tree.signal(SIGKILL)
        }
    }

    private final class Run: Sendable {
        private struct State {
            var output = Data()
            var hasExited = false
            var continuation: CheckedContinuation<Answer?, Never>?
        }

        private let state: Mutex<State>
        let endOfFile = DispatchSemaphore(value: 0)

        init(_ continuation: CheckedContinuation<Answer?, Never>) { state = Mutex(State(continuation: continuation)) }

        var hasExited: Bool { state.withLock { $0.hasExited } }
        func append(_ chunk: Data) { state.withLock { $0.output.append(chunk) } }
        func markExited() { state.withLock { $0.hasExited = true } }
        func finish(status: Int32) { take { Answer(status: status, output: $0) } }
        func giveUp() { take { _ in nil } }

        private func take(_ answer: (Data) -> Answer?) {
            let (waiter, output) = state.withLock { state in
                defer { state.continuation = nil }
                return (state.continuation, state.output)
            }
            waiter?.resume(returning: answer(output))
        }
    }
}
