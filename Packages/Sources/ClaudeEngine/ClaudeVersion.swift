import Foundation

// See docs/notes/implementation-notes.md#cli-version-warning
enum ClaudeVersion {
    private static let oldestSupported = [2, 1, 345]

    /// nil when the version is recent enough or `output` does not start with one.
    static func advisory(for output: String) -> String? {
        guard let match = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefixMatch(of: /([0-9]+)\.([0-9]+)\.([0-9]+)/) else { return nil }
        let parts = [match.1, match.2, match.3].compactMap { Int($0) }
        guard parts.count == 3, parts.lexicographicallyPrecedes(oldestSupported) else { return nil }
        let oldest = oldestSupported.map(String.init).joined(separator: ".")
        return "Claude Code \(match.0) is older than \(oldest). Auto mode stops working in older versions on "
            + "February 16, 2027. Run “claude update”."
    }

    /// What `--version` prints; nil when it can't run or takes longer than `limit`.
    static func output(of executable: URL, environment: [String: String],
                       limit: Duration = .seconds(5)) async -> String? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = executable
        process.arguments = ["--version"]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let (answers, answer) = AsyncStream.makeStream(of: String.self)
        let reader = stdout.fileHandleForReading
        Thread.detachNewThread {
            if let data = try? reader.readToEnd() { answer.yield(String(decoding: data, as: UTF8.self)) }
            answer.finish()
        }
        let timer = Task.detached {
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            answer.finish()
        }
        let output = await answers.first { _ in true }
        if output != nil { timer.cancel() }
        return output
    }
}
