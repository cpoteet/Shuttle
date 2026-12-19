import Foundation
import ShuttleCore
import Synchronization

/// Writing to a child that has exited must throw, not kill the app. `Process` resets
/// signal dispositions in the child, so the CLI and its commands keep the default.
private let ignoreSIGPIPE: Void = {
    _ = signal(SIGPIPE, SIG_IGN)
}()

/// One long-lived `claude` process. A `result` line ends a turn, not the session: stdin
/// stays open and stdout is read until the process exits, so background-task events and
/// the turn the CLI starts on its own after a task finishes are never lost.
///
/// Ordering: stdout and stderr are read by one thread each, and those threads and the
/// termination handler only post raw items into `raw`, an `AsyncStream` read by a single
/// pump task. The pump hands each item to the actor in order, so lines are decoded and
/// events yielded in the order the bytes arrived. `send` yields its events synchronously
/// on the actor, between pump steps. Writes to stdin run on `StdinWriter`'s queue, off the
/// actor, so a write blocked on a full pipe never keeps `close()` from stopping the CLI.
///
/// Ending: the session ends once the process has exited and both pipes have reached
/// EOF, or `drainAfterExit` after the exit when a grandchild holds a pipe open. Ending
/// flushes the last partial line, yields `.failure` (for a non-zero exit with stderr text,
/// unless the session itself signalled the process), then `.ended(exitCode:)`, then
/// finishes `events`.
/// Only `finishSession` yields `.ended`, and it runs once.
///
/// Quitting: `terminateNow()` sends SIGTERM to the CLI's process group at once, from any
/// thread, for an app that is about to exit and cannot wait for `close()` (what that
/// group holds: see `ProcessGroupSignaller`).
actor ClaudeLiveSession: LiveSession {
    nonisolated let events: AsyncStream<EngineEvent>
    /// The command line the process was started with. For tests.
    nonisolated let launchArguments: [String]

    private enum Raw: Sendable {
        case stdout(Data)
        case stdoutEOF
        case stderr(Data)
        case stderrEOF
        case exited(Int32)
        case drainDeadline
    }

    private static let stderrTailLimit = 4096

    private let process: Process
    /// Signals the process group from outside the actor, for `terminateNow()`.
    private nonisolated let group: ProcessGroupSignaller
    private let stdin: StdinWriter
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let raw: AsyncStream<Raw>.Continuation
    private let closeGrace: Duration
    private let killGrace: Duration
    private let drainAfterExit: Duration

    private var buffer = NDJSONLineBuffer()
    private var mapper = ClaudeEventMapper()
    private var stderrTail = Data()
    private var stdoutDone = false
    private var stderrDone = false
    private var exitCode: Int32?
    private var hasEnded = false
    private var stdinClosed = false
    /// Set when `close()` sends SIGTERM or SIGKILL: the exit that causes is not a failure.
    /// An exit after a plain stdin close is the CLI's own and is reported as usual.
    private var stoppedBySignal = false
    /// Set when the process could not be stopped and the session was ended without an exit.
    private var endedWithoutExit = false
    private var closing: Task<Void, Never>?
    private var endWaiters: [UUID: (continuation: CheckedContinuation<Bool, Never>, timer: Task<Void, Never>)] = [:]

    /// Starts the process. Throws if it cannot be launched (missing executable or folder).
    /// - Parameters:
    ///   - closeGrace: how long `close()` waits for an exit after closing stdin before it
    ///     sends SIGTERM.
    ///   - killGrace: how long it then waits before SIGKILL.
    ///   - drainAfterExit: how long the session waits, after the exit, for both pipes to
    ///     reach EOF.
    init(executable: URL, arguments: [String], environment: [String: String], folder: URL,
         closeGrace: Duration = .seconds(5), killGrace: Duration = .seconds(2),
         drainAfterExit: Duration = .seconds(2)) throws {
        _ = ignoreSIGPIPE
        let (events, continuation) = AsyncStream.makeStream(of: EngineEvent.self)
        let (rawItems, raw) = AsyncStream.makeStream(of: Raw.self)
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let group = ProcessGroupSignaller()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { process in
            group.exited()
            let code = process.terminationReason == .uncaughtSignal
                ? 128 + process.terminationStatus : process.terminationStatus
            raw.yield(.exited(code))
        }

        self.events = events
        self.launchArguments = arguments
        self.process = process
        self.group = group
        self.stdin = StdinWriter(stdinPipe.fileHandleForWriting)
        self.continuation = continuation
        self.raw = raw
        self.closeGrace = closeGrace
        self.killGrace = killGrace
        self.drainAfterExit = drainAfterExit

        try process.run()
        group.launched(process.processIdentifier)
        Self.read(stdoutPipe.fileHandleForReading, name: "stdout",
                  chunk: { raw.yield(.stdout($0)) }, eof: { raw.yield(.stdoutEOF) })
        Self.read(stderrPipe.fileHandleForReading, name: "stderr",
                  chunk: { raw.yield(.stderr($0)) }, eof: { raw.yield(.stderrEOF) })
        // The single pump. Weak, so a session dropped without close() can deinit.
        Task { [weak self] in
            for await item in rawItems {
                guard let self else { return }
                await self.handle(item)
            }
        }
    }

    deinit {
        // Dropped without close(): don't leave the CLI running.
        if process.isRunning { process.terminate() }
        continuation.finish()
        raw.finish()
    }

    // MARK: - LiveSession

    func send(_ input: UserInput) async throws {
        guard closing == nil, !hasEnded, exitCode == nil else { throw ClaudeEngineError.sessionNotRunning }
        let line = try Self.userMessageLine(input)
        // Before the write, so output caused by this message can't be mapped first.
        emit(mapper.userMessageSent())
        let writer = stdin
        // The body runs on the actor, so the write is queued before any later close of stdin.
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            writer.write(line) { continuation.resume(returning: $0) }
        }
        if case .failure(let error) = result { throw Self.sendError(error) }
    }

    nonisolated func terminateNow() {
        group.terminate()
    }

    /// The CLI's pid once it has launched. For tests.
    nonisolated var processID: pid_t? { group.pid }

    /// Whether the pump has seen the process exit. For tests.
    var hasExited: Bool { exitCode != nil }

    func close() async {
        if let closing {
            await closing.value
            return
        }
        let shutdown = Task { await self.shutDown() }
        closing = shutdown
        await shutdown.value
    }

    // MARK: - Closing

    private func shutDown() async {
        // Queued after any pending write; never waited on, so a write blocked on a full
        // pipe can't stall the close. Stopping the child fails that write with EPIPE.
        closeStdin()
        if await waitForEnd(within: closeGrace) { return }
        stop(with: SIGTERM)
        if await waitForEnd(within: killGrace) { return }
        stop(with: SIGKILL)
        // The exit, then at most `drainAfterExit` for the pipes.
        if await waitForEnd(within: drainAfterExit + .seconds(5)) { return }
        // Still not ended after SIGKILL (should not happen): end the stream anyway, as the
        // LiveSession contract requires, and say so.
        endedWithoutExit = true
        finishSession()
    }

    private func stop(with signal: Int32) {
        guard exitCode == nil, process.isRunning else { return }
        stoppedBySignal = true
        if signal == SIGTERM {
            process.terminate()
        } else {
            kill(process.processIdentifier, signal)
        }
    }

    private func closeStdin() {
        guard !stdinClosed else { return }
        stdinClosed = true
        stdin.close()
    }

    /// True once the session has ended; false if `timeout` passed first.
    private func waitForEnd(within timeout: Duration) async -> Bool {
        if hasEnded { return true }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.endWaitTimedOut(id)
            }
            endWaiters[id] = (continuation, timer)
        }
    }

    private func endWaitTimedOut(_ id: UUID) {
        endWaiters.removeValue(forKey: id)?.continuation.resume(returning: false)
    }

    // MARK: - The pump

    private func handle(_ item: Raw) {
        guard !hasEnded else { return }
        switch item {
        case .stdout(let data):
            for line in buffer.append(data) { emit(mapper.map(line: line)) }
        case .stdoutEOF:
            flushPartialLine()
            stdoutDone = true
        case .stderr(let data):
            stderrTail.append(data)
            if stderrTail.count > Self.stderrTailLimit {
                stderrTail = Data(stderrTail.suffix(Self.stderrTailLimit))
            }
        case .stderrEOF:
            stderrDone = true
        case .exited(let code):
            exitCode = code
            let raw = raw
            let delay = drainAfterExit
            Task {
                try? await Task.sleep(for: delay)
                raw.yield(.drainDeadline)
            }
        case .drainDeadline:
            finishSession()
        }
        if exitCode != nil, stdoutDone, stderrDone { finishSession() }
    }

    private func flushPartialLine() {
        if let rest = buffer.finish() { emit(mapper.map(line: rest)) }
    }

    /// Yields the final events and finishes the stream. Runs once.
    private func finishSession() {
        guard !hasEnded, exitCode != nil || endedWithoutExit else { return }
        hasEnded = true
        flushPartialLine()
        // -1: no exit status was ever seen (never the code of a real exit or signal death).
        let code = exitCode ?? -1
        let stderrText = String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if endedWithoutExit {
            continuation.yield(.failure(message: "Claude did not exit after being stopped."))
        } else if !stoppedBySignal, !group.wasTerminated, code != 0, !stderrText.isEmpty {
            continuation.yield(.failure(message: stderrText))
        }
        continuation.yield(.ended(exitCode: code))
        continuation.finish()
        raw.finish()
        closeStdin()
        let waiters = endWaiters.values
        endWaiters = [:]
        for waiter in waiters {
            waiter.timer.cancel()
            waiter.continuation.resume(returning: true)
        }
    }

    private func emit(_ events: [EngineEvent]) {
        for event in events { continuation.yield(event) }
    }

    // MARK: - Helpers

    /// A write to a child that is gone (EPIPE) means the session is over; anything else
    /// keeps its own text.
    private static func sendError(_ error: any Error) -> ClaudeEngineError {
        if let engineError = error as? ClaudeEngineError { return engineError }
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [nsError, underlying].compactMap({ $0 })
        where candidate.domain == NSPOSIXErrorDomain && candidate.code == Int(EPIPE) {
            return .sessionNotRunning
        }
        return .writeFailed(error.localizedDescription)
    }

    /// One stream-json user message, newline-terminated. JSON escapes newlines in the
    /// text, so the message is always a single line.
    static func userMessageLine(_ input: UserInput) throws -> Data {
        struct Message: Encodable {
            struct Body: Encodable {
                struct Block: Encodable {
                    let type = "text"
                    let text: String
                }
                let role = "user"
                let content: [Block]
            }
            let type = "user"
            let message: Body
        }
        var line = try JSONEncoder().encode(Message(message: .init(content: [.init(text: input.text)])))
        line.append(0x0A)
        return line
    }

    /// Reads `handle` on its own thread until EOF or a read error. Blocking reads keep
    /// the chunks of one pipe strictly in order.
    private static func read(_ handle: FileHandle, name: String,
                             chunk: @escaping @Sendable (Data) -> Void, eof: @escaping @Sendable () -> Void) {
        let thread = Thread {
            let descriptor = handle.fileDescriptor
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    chunk(Data(bytes[0..<count]))
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            eof()
            // Keeps the handle (and its descriptor) alive until reading is done.
            withExtendedLifetime(handle) {}
        }
        thread.name = "ClaudeLiveSession \(name)"
        thread.start()
    }
}

/// Sends SIGTERM to the CLI's process group for `terminateNow()`, from any thread.
/// `Process` starts the child as the leader of a new process group, so the signal reaches
/// the CLI and any children still in that group; the real CLI runs background commands in
/// their own process groups and stops them itself on SIGTERM (seen in live runs). Nothing
/// is sent once the exit has been seen: the pid may then belong to another process.
private final class ProcessGroupSignaller: Sendable {
    private struct State {
        var pid: pid_t?
        var exited = false
        var terminated = false
    }
    private let state = Mutex(State())

    func launched(_ pid: pid_t) { state.withLock { $0.pid = pid } }

    var pid: pid_t? { state.withLock { $0.pid } }

    /// Called from the termination handler, after the process has been reaped.
    func exited() { state.withLock { $0.exited = true } }

    /// Whether `terminate()` sent a signal; the exit it causes is not a failure.
    var wasTerminated: Bool { state.withLock { $0.terminated } }

    func terminate() {
        state.withLock { state in
            guard let pid = state.pid, pid > 0, !state.exited else { return }
            state.terminated = true
            // The group when the CLI leads one (always, with `Process`); else the CLI alone.
            if getpgid(pid) == pid {
                kill(-pid, SIGTERM)
            } else {
                kill(pid, SIGTERM)
            }
        }
    }
}

/// Writes to the child's stdin on its own serial queue, in order. A write blocks while the
/// pipe is full; running it here keeps the actor free, so `close()` can still stop the
/// child, which fails the blocked write with EPIPE and lets the queue drain.
private final class StdinWriter: Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "ClaudeLiveSession.stdin")
    /// Touched only on `queue`; a Mutex so the class is Sendable without `@unchecked`.
    private let closed = Mutex(false)

    init(_ handle: FileHandle) { self.handle = handle }

    /// Queues `data` after every earlier write and close; `done` gets the outcome.
    func write(_ data: Data, done: @escaping @Sendable (Result<Void, any Error>) -> Void) {
        queue.async { [self] in
            guard !closed.withLock({ $0 }) else {
                done(.failure(ClaudeEngineError.sessionNotRunning))
                return
            }
            done(Result { try handle.write(contentsOf: data) })
        }
    }

    /// Closes stdin once the writes already queued have finished (or failed).
    func close() {
        queue.async { [self] in
            let wasClosed = closed.withLock { value in
                defer { value = true }
                return value
            }
            if !wasClosed { try? handle.close() }
        }
    }
}
