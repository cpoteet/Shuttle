// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Services/CodexService.swift, Apache License 2.0. Changed: own process group, stderr tail, graded close, line framing off the main actor.

import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#sigpipe-is-ignored
private let ignoreSIGPIPE: Void = {
    _ = signal(SIGPIPE, SIG_IGN)
}()

protocol CodexTransport: Sendable {
    /// `line` without its newline.
    func write(_ line: Data) async throws
    /// Each line without its newline; finishes when the server can send no more.
    var lines: AsyncStream<Data> { get }
    func close() async
    /// Best effort and synchronous, for quitting the app.
    func terminateNow()
    /// Read once `lines` has finished.
    func exitStatus() async -> (exitCode: Int32, stderrTail: String)
}

// See docs/notes/implementation-notes.md#codex-connection
final class ProcessTransport: CodexTransport {
    let lines: AsyncStream<Data>

    private static let stderrTailLimit = 4096

    private let process: Process
    private let group: ProcessGroup
    private let stdin: LineWriter
    private let state: TransportState
    private let closeGrace: Duration
    private let killGrace: Duration
    private let drainAfterExit: Duration

    init(executable: URL, environment: [String: String], folder: URL, closeGrace: Duration = .seconds(1),
         killGrace: Duration = .seconds(2), drainAfterExit: Duration = .seconds(2)) throws {
        _ = ignoreSIGPIPE
        let (lines, linesOut) = AsyncStream.makeStream(of: Data.self)
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let state = TransportState()
        let group = ProcessGroup()

        let process = Process()
        process.executableURL = executable
        process.arguments = ["app-server"]
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { process in
            group.exited()
            let code = process.terminationReason == .uncaughtSignal
                ? 128 + process.terminationStatus : process.terminationStatus
            let waiters = state.withLock { state in
                state.exitCode = code
                defer { state.waiters = [:] }
                return state.waiters.values
            }
            for waiter in waiters { waiter.resume(returning: true) }
            // A command the server left running may hold stdout open.
            Task {
                try? await Task.sleep(for: drainAfterExit)
                linesOut.finish()
            }
        }

        self.lines = lines
        self.process = process
        self.group = group
        self.stdin = LineWriter(stdinPipe.fileHandleForWriting)
        self.state = state
        self.closeGrace = closeGrace
        self.killGrace = killGrace
        self.drainAfterExit = drainAfterExit

        try process.run()
        group.launched(process.processIdentifier)
        Self.read(stdoutPipe.fileHandleForReading, name: "stdout", chunk: { chunk, buffer in
            for line in buffer.append(chunk) { linesOut.yield(line) }
        }, eof: { buffer in
            if let rest = buffer.finish() { linesOut.yield(rest) }
            linesOut.finish()
        })
        Self.read(stderrPipe.fileHandleForReading, name: "stderr", chunk: { chunk, _ in
            state.withLock { state in
                state.stderrTail.append(chunk)
                if state.stderrTail.count > Self.stderrTailLimit {
                    let tail = state.stderrTail.suffix(Self.stderrTailLimit)
                    let isContinuation = { (byte: UInt8) in byte & 0xC0 == 0x80 }
                    state.stderrTail = Data(tail.drop(while: isContinuation))
                }
            }
        }, eof: { _ in
            state.withLock { $0.stderrDone = true }
        })
    }

    deinit {
        group.signal(SIGTERM)
    }

    func write(_ line: Data) async throws {
        var framed = line
        framed.append(0x0A)
        try await stdin.write(framed)
    }

    func close() async {
        let shutdown = state.withLock { state in
            if let closing = state.closing { return closing }
            let task = Task { await self.shutDown() }
            state.closing = task
            return task
        }
        await shutdown.value
    }

    func terminateNow() {
        group.signal(SIGTERM)
    }

    func exitStatus() async -> (exitCode: Int32, stderrTail: String) {
        _ = await waitForExit(within: drainAfterExit)
        let deadline = ContinuousClock.now + .milliseconds(200)
        while !state.withLock({ $0.stderrDone }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return state.withLock { state in
            // -1: no exit was seen.
            (state.exitCode ?? -1, String(decoding: state.stderrTail, as: UTF8.self))
        }
    }

    // MARK: - Closing

    // See docs/notes/implementation-notes.md#codex-connection
    private func shutDown() async {
        stdin.close()
        if await waitForExit(within: closeGrace) { return }
        group.signal(SIGTERM)
        if await waitForExit(within: killGrace) { return }
        group.signal(SIGKILL)
        _ = await waitForExit(within: .seconds(1))
    }

    /// True once the process has exited; false if `timeout` passed first.
    private func waitForExit(within timeout: Duration) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let exited = state.withLock { state in
                if state.exitCode != nil { return true }
                state.waiters[id] = continuation
                return false
            }
            if exited {
                continuation.resume(returning: true)
                return
            }
            Task { [state] in
                try? await Task.sleep(for: timeout)
                state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(returning: false)
            }
        }
    }

    /// Blocking reads on a thread of its own keep the chunks of one pipe in order.
    private static func read(_ handle: FileHandle, name: String,
                             chunk: @escaping @Sendable (Data, inout NDJSONLineBuffer) -> Void,
                             eof: @escaping @Sendable (inout NDJSONLineBuffer) -> Void) {
        let thread = Thread {
            let descriptor = handle.fileDescriptor
            var buffer = NDJSONLineBuffer()
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    chunk(Data(bytes[0..<count]), &buffer)
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            eof(&buffer)
            withExtendedLifetime(handle) {}
        }
        thread.name = "CodexTransport \(name)"
        thread.start()
    }
}

private final class TransportState: Sendable {
    struct Fields {
        var exitCode: Int32?
        var stderrTail = Data()
        var stderrDone = false
        var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        var closing: Task<Void, Never>?
    }
    private let fields = Mutex(Fields())

    func withLock<Value>(_ body: (inout Fields) -> Value) -> Value {
        fields.withLock { body(&$0) }
    }
}

// See docs/notes/implementation-notes.md#process-group-on-quit
private final class ProcessGroup: Sendable {
    private struct State {
        var pid: pid_t?
        var exited = false
    }
    private let state = Mutex(State())

    func launched(_ pid: pid_t) { state.withLock { $0.pid = pid } }

    /// Called from the termination handler, after the process has been reaped.
    func exited() { state.withLock { $0.exited = true } }

    func signal(_ signal: Int32) {
        state.withLock { state in
            guard let pid = state.pid, pid > 0, !state.exited else { return }
            if getpgid(pid) == pid {
                kill(-pid, signal)
            } else {
                kill(pid, signal)
            }
        }
    }
}

// See docs/notes/implementation-notes.md#stdin-ordering
private final class LineWriter: Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "CodexTransport.stdin")
    /// Touched only on `queue`; a Mutex so the class is Sendable without `@unchecked`.
    private let closed = Mutex(false)

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard !closed.withLock({ $0 }) else {
                    continuation.resume(throwing: CodexError.closed)
                    return
                }
                do {
                    try handle.write(contentsOf: data)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: Self.isBrokenPipe(error) ? CodexError.closed : error)
                }
            }
        }
    }

    func close() {
        queue.async { [self] in
            let wasClosed = closed.withLock { value in
                defer { value = true }
                return value
            }
            if !wasClosed { try? handle.close() }
        }
    }

    private static func isBrokenPipe(_ error: any Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        return [nsError, underlying].compactMap { $0 }.contains {
            $0.domain == NSPOSIXErrorDomain && $0.code == Int(EPIPE)
        }
    }
}
