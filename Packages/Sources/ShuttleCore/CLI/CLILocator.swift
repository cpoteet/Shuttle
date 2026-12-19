import Foundation

/// Finds the agent CLIs and builds the environment used to spawn them.
///
/// A Mac app launched from Finder inherits a minimal PATH without Homebrew, nvm or
/// npm-global, so the CLI (a `node` script) can fail to start. The PATH here is the
/// login shell's PATH plus well-known tool folders. Logic ported from Clarc's
/// `ClaudeService` (resolvedShellPath, findClaudeBinary).
public actor CLILocator {
    public static let shared = CLILocator()

    private let shell: any ShellRunner
    private let fileManager: FileManager
    private let home: String
    private let candidateFolders: [String]
    private var cachedPath: String?
    private var pathRead: Task<(path: String, cacheable: Bool), Never>?
    /// Executables found so far, by name. Misses are not cached, so a CLI installed
    /// while the app runs is found on the next call.
    private var located: [String: URL] = [:]

    /// - Parameter candidateFolders: folders searched before the login shell;
    ///   `nil` uses the default four built from `home`.
    public init(
        shell: any ShellRunner = LoginShell(),
        fileManager: FileManager = .default,
        home: String = NSHomeDirectory(),
        candidateFolders: [String]? = nil
    ) {
        self.shell = shell
        self.fileManager = fileManager
        self.home = home
        self.candidateFolders = candidateFolders ?? [
            "/usr/local/bin",
            "/opt/homebrew/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
        ]
    }

    /// The process environment with PATH replaced by the resolved PATH.
    public func environment() async -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = await resolvedPath()
        return env
    }

    /// Finds an executable by name: a still-executable earlier hit, then candidate
    /// folders, then the login shell.
    public func locate(_ name: String) async -> URL? {
        if let hit = located[name], isExecutableFile(hit.path) { return hit }
        located[name] = nil
        guard let found = await search(name) else { return nil }
        located[name] = found
        return found
    }

    private func search(_ name: String) async -> URL? {
        for folder in candidateFolders {
            let path = (folder as NSString).appendingPathComponent(name)
            if isExecutableFile(path) { return URL(fileURLWithPath: path) }
        }
        guard let path = await markedShellValue("whence -p -- \(Self.shellQuoted(name))") else { return nil }
        guard !path.isEmpty, isExecutableFile(path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// `value` as one single-quoted shell word; an embedded `'` becomes `'\''`.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func resolvedPath() async -> String {
        if let cachedPath { return cachedPath }
        let read: Task<(path: String, cacheable: Bool), Never>
        if let pathRead {
            read = pathRead
        } else {
            read = Task { await self.buildPath() }
            pathRead = read
        }
        let result = await read.value
        // Only the read that finished may be cleared: a waiter that resumes late must
        // not drop a newer read that started after this one failed.
        if pathRead == read { pathRead = nil }
        if result.cacheable { cachedPath = result.path }
        return result.path
    }

    /// Builds the PATH; `cacheable` is false when the login shell read failed,
    /// so a transient failure does not stick.
    private func buildPath() async -> (path: String, cacheable: Bool) {
        var entries: [String] = []
        var seen = Set<String>()
        func add(_ raw: Substring) {
            let entry = raw.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty, seen.insert(entry).inserted else { return }
            entries.append(entry)
        }

        let shellPath = await markedShellValue("print -rn -- $PATH")
        shellPath?.split(separator: ":").forEach(add)
        for folder in ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
                       "\(home)/.local/bin", "\(home)/.npm-global/bin"] {
            add(Substring(folder))
        }
        if let nvmBin = latestNvmBin() { add(Substring(nvmBin)) }
        if let existing = ProcessInfo.processInfo.environment["PATH"] {
            existing.split(separator: ":").forEach(add)
        }
        return (entries.joined(separator: ":"), shellPath != nil)
    }

    static let beginMarker = "__SHUTTLE_BEGIN__"
    static let endMarker = "__SHUTTLE_END__"

    /// Runs `command` in the login shell between markers, so rc-file output on
    /// stdout cannot leak into the answer. Nil on failure, missing markers, or empty value.
    private func markedShellValue(_ command: String) async -> String? {
        let script = "print -rn -- \(Self.beginMarker); \(command); print -rn -- \(Self.endMarker)"
        guard let output = try? await shell.run(script),
              let begin = output.range(of: Self.beginMarker),
              let end = output.range(of: Self.endMarker, range: begin.upperBound..<output.endIndex)
        else { return nil }
        let value = output[begin.upperBound..<end.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// The `bin` folder of the newest nvm-installed Node that has a `node` binary.
    private func latestNvmBin() -> String? {
        let root = "\(home)/.nvm/versions/node"
        guard let versions = try? fileManager.contentsOfDirectory(atPath: root) else { return nil }
        let newestFirst = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return newestFirst.map { "\(root)/\($0)/bin" }.first { isExecutableFile("\($0)/node") }
    }

    private func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && fileManager.isExecutableFile(atPath: path)
    }
}
