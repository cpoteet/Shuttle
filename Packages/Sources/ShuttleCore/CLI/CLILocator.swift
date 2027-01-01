import Foundation

// The PATH logic is ported from Clarc's `ClaudeService`; see docs/notes/implementation-notes.md#finding-the-cli
public actor CLILocator {
    public static let shared = CLILocator()

    private let shell: any ShellRunner
    private nonisolated(unsafe) let fileManager: FileManager
    private let home: String
    private let homebrewPrefixes: [String]
    private var cachedPath: String?
    private var pathRead: Task<(path: String, cacheable: Bool), Never>?
    /// Misses are not cached, so a CLI installed while the app runs is found on the next call.
    private var located: [String: URL] = [:]

    /// nil searches Homebrew's own prefixes.
    public init(
        shell: any ShellRunner = LoginShell(),
        fileManager: FileManager = .default,
        home: String = NSHomeDirectory(),
        homebrewPrefixes: [String]? = nil
    ) {
        self.shell = shell
        self.fileManager = fileManager
        self.home = home
        self.homebrewPrefixes = homebrewPrefixes ?? HomebrewInstall.defaultPrefixes
    }

    public func environment() async -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = await resolvedPath()
        return env
    }

    /// A still-installed earlier hit, then each Homebrew prefix. Nothing outside Homebrew is ever returned.
    public func locate(_ name: String) -> URL? {
        if let hit = located[name], isHomebrewExecutable(hit) { return hit }
        located[name] = nil
        for prefix in homebrewPrefixes {
            let candidate = URL(fileURLWithPath: prefix).appendingPathComponent("bin/\(name)")
            guard isHomebrewExecutable(candidate) else { continue }
            located[name] = candidate
            return candidate
        }
        return nil
    }

    /// A copy Homebrew didn't install, only to tell the user about it: Shuttle never runs it.
    public nonisolated func copyElsewhere(_ name: String) -> URL? {
        let folders = ["\(home)/.local/bin", "/usr/local/bin", "\(home)/.npm-global/bin", latestNvmBin()]
        return folders.compactMap(\.self).map { URL(fileURLWithPath: "\($0)/\(name)") }
            .first { isExecutableFile($0.path) && !isHomebrewExecutable($0) }
    }

    private nonisolated func isHomebrewExecutable(_ url: URL) -> Bool {
        isExecutableFile(url.path) && HomebrewInstall(executable: url, prefixes: homebrewPrefixes) != nil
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
        // See docs/notes/implementation-notes.md#reading-values-from-the-login-shell
        if pathRead == read { pathRead = nil }
        if result.cacheable { cachedPath = result.path }
        return result.path
    }

    /// `cacheable` is false when the login shell read failed, so a transient failure does not stick.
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

    /// Markers keep rc-file output out of the answer. nil on failure, missing markers or an empty value.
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
    private nonisolated func latestNvmBin() -> String? {
        let root = "\(home)/.nvm/versions/node"
        guard let versions = try? fileManager.contentsOfDirectory(atPath: root) else { return nil }
        let newestFirst = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return newestFirst.map { "\(root)/\($0)/bin" }.first { isExecutableFile("\($0)/node") }
    }

    private nonisolated func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && fileManager.isExecutableFile(atPath: path)
    }
}
