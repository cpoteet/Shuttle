import Foundation
import Synchronization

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

    /// The file behind a path, links followed; another version is another file.
    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private static let knownOutputs = Mutex<[FileIdentity: String]>([:])
    private struct Reading: Hashable {
        let file: FileIdentity
        let limit: Duration
    }

    private static let readings = Mutex<[Reading: Task<String?, Never>]>([:])

    /// What `--version` prints; nil when it can't run or takes longer than `limit`. Runs once per file.
    public static func output(of executable: URL, environment: [String: String],
                              limit: Duration = .seconds(5)) async -> String? {
        let file = FileIdentity(executable)
        if let file, let known = knownOutputs.withLock({ $0[file] }) { return known }
        guard let file else { return await freshOutput(of: executable, environment: environment, limit: limit) }
        // Its own task, so a caller that is cancelled doesn't end the reading for the others.
        let key = Reading(file: file, limit: limit)
        let reading = readings.withLock { readings in
            if let running = readings[key] { return running }
            let reading = Task.detached { () -> String? in
                let output = await freshOutput(of: executable, environment: environment, limit: limit)
                if let output, CLIVersion.isReadable(output) { knownOutputs.withLock { $0[file] = output } }
                _ = Self.readings.withLock { $0.removeValue(forKey: key) }
                return output
            }
            readings[key] = reading
            return reading
        }
        return await reading.value
    }

    /// The version comes first, after the product's name at most: a warning that names one isn't kept.
    private static func isReadable(_ output: String) -> Bool {
        output.prefixMatch(of: /\s*([a-z-]+ )?[0-9]+\.[0-9]+\.[0-9]+/) != nil
    }

    private static func freshOutput(of executable: URL, environment: [String: String],
                                    limit: Duration) async -> String? {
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
