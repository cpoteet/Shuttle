import Foundation

public struct CLIVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    private let parts: [Int]

    public init(_ major: Int, _ minor: Int, _ patch: Int) { parts = [major, minor, patch] }

    /// Reads `X.Y.Z` at the start of the trimmed text, after `prefix`; nil when the text starts with anything else.
    public init?(_ text: String, after prefix: String = "") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix),
              let match = trimmed.dropFirst(prefix.count).prefixMatch(of: /([0-9]+)\.([0-9]+)\.([0-9]+)/)
        else { return nil }
        let parts = [match.1, match.2, match.3].compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (lhs: CLIVersion, rhs: CLIVersion) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    /// What `--version` prints; nil when it can't run or takes longer than `limit`.
    public static func output(of executable: URL, environment: [String: String],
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
