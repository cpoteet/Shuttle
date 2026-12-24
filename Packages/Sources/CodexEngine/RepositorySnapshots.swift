import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-command-changes
actor RepositorySnapshots {
    static let previewLineLimit = 20_000
    static let previewFileLimit = 100

    private struct Repository {
        let git: URL
        let root: URL
        /// Shuttle's own git folder: the index and the objects of the snapshots.
        let store: URL
    }

    private enum State {
        case unopened, unavailable
        case open(Repository)
    }

    private let folder: URL
    private let timeout: TimeInterval
    private var state = State.unopened
    private var baseline: String?

    init(folder: URL, timeout: TimeInterval = 10) {
        self.folder = folder
        self.timeout = timeout
    }

    deinit {
        if case .open(let repository) = state { try? FileManager.default.removeItem(at: repository.store) }
    }

    var hasBaseline: Bool { baseline != nil }

    /// Looks again when the folder was no repository before.
    func begin() async {
        guard let repository = await opened() else { return }
        baseline = await tree(repository)
    }

    /// What changed since the last call or `begin`; empty outside a repository.
    func changes() async -> [FileChange] {
        guard case .open(let repository) = state, let before = baseline, let after = await tree(repository) else {
            return []
        }
        baseline = after
        return before == after ? [] : await difference(repository, before, after)
    }

    // MARK: - Snapshots

    private func opened() async -> Repository? {
        if case .open(let repository) = state { return repository }
        guard case .unopened = state, let git = Self.gitExecutable,
              let answer = await run(git, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-path",
                                           "index", "--git-path", "objects", "--git-common-dir", "--show-object-format"],
                                     in: folder) else { return nil }
        let lines = String(decoding: answer, as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.count == 5 else { return nil }
        Self.removeLeftovers()
        let store = Self.stores.appending(path: Self.prefix + "\(getpid())-\(UUID().uuidString)")
        let repository = Repository(git: git, root: URL(fileURLWithPath: lines[0]), store: store)
        guard await run(git, ["init", "--quiet", "--bare", "--template=", "--object-format=\(lines[4])", store.path],
                        in: folder) != nil else { return nil }
        do {
            let files = FileManager.default
            let info = store.appending(path: "info")
            let objectsInfo = store.appending(path: "objects").appending(path: "info")
            try files.createDirectory(at: info, withIntermediateDirectories: true)
            try files.createDirectory(at: objectsInfo, withIntermediateDirectories: true)
            try Data((lines[2] + "\n").utf8).write(to: objectsInfo.appending(path: "alternates"))
            try Data("* -ident -filter -working-tree-encoding\n".utf8)
                .write(to: info.appending(path: "attributes"))
            try? files.copyItem(atPath: lines[1], toPath: store.appending(path: "index").path)
            let excluded = URL(fileURLWithPath: lines[3]).appending(path: "info").appending(path: "exclude")
            try? files.copyItem(at: excluded, to: info.appending(path: "exclude"))
        } catch {
            try? FileManager.default.removeItem(at: store)
            return nil
        }
        state = .open(repository)
        return repository
    }

    static let prefix = "shuttle-snapshots-"
    private static let stores = FileManager.default.temporaryDirectory

    /// What an app that has quit left behind: its last sessions never got to remove theirs.
    static func removeLeftovers() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: stores.path)) ?? [] where name.hasPrefix(prefix) {
            guard let owner = name.dropFirst(prefix.count).split(separator: "-").first.flatMap({ pid_t($0) }),
                  kill(owner, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: stores.appending(path: name))
        }
    }

    private func tree(_ repository: Repository) async -> String? {
        // `add` fails for one unreadable file and still takes the others.
        _ = await run(repository, ["add", "--all", "--ignore-errors", "--", "."], allowsFailure: true)
        guard case .open = state, let answer = await run(repository, ["write-tree"]) else { return nil }
        return String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Differences

    private func difference(_ repository: Repository, _ before: String, _ after: String) async -> [FileChange] {
        let compare = ["diff-tree", "-r", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color"]
        guard let status = await run(repository, compare + ["--name-status", "-z", before, after]),
              let counts = await run(repository, compare + ["--numstat", "-z", before, after]) else { return [] }
        let names = Self.fields(status)
        let files = stride(from: 0, to: names.count - 1, by: 2).map { (status: names[$0], path: names[$0 + 1]) }
        let lines = Self.fields(counts).map(Self.lineCount)
        guard files.count == lines.count else { return [] }
        let total = lines.reduce(0) { sum, count in
            if case .totals(let added, let removed) = count { sum + added + removed } else { sum }
        }
        var patches: [String] = []
        if files.count <= Self.previewFileLimit, total <= Self.previewLineLimit,
           let patch = await run(repository, compare + ["--patch", before, after]) {
            patches = Self.patches(String(decoding: patch, as: UTF8.self))
        }
        return files.indices.map { index in
            let hunks = patches.count == files.count ? CodexItems.unifiedHunks(patches[index]) : []
            return FileChange(path: repository.root.appending(path: files[index].path).path,
                              isNewFile: files[index].status == "A", isDeleted: files[index].status == "D",
                              isFromCommand: true, hunks: hunks, lineCount: hunks.isEmpty ? lines[index] : .inHunks)
        }
    }

    private static func fields(_ output: Data) -> [String] {
        output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Git writes "-" for a file that isn't text.
    private static func lineCount(_ field: String) -> FileChange.LineCount {
        let parts = field.split(separator: "\t", maxSplits: 2)
        guard parts.count == 3, let added = Int(parts[0]), let removed = Int(parts[1]) else { return .unknown }
        return .totals(added: added, removed: removed)
    }

    private static func patches(_ patch: String) -> [String] {
        ("\n" + patch).components(separatedBy: "\ndiff --git ").dropFirst().map { $0 }
    }

    // MARK: - Git

    /// Never `/usr/bin/git`, which offers to install the developer tools when they are missing.
    private static let gitExecutable = [
        "/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ].first(where: FileManager.default.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))

    private func run(_ repository: Repository, _ arguments: [String], allowsFailure: Bool = false) async -> Data? {
        await run(repository.git, ["--git-dir=\(repository.store.path)", "--work-tree=\(repository.root.path)",
                                   "-c", "core.bare=false", "-c", "core.fsmonitor=false", "-c", "core.safecrlf=false",
                                   "-c", "advice.addEmbeddedRepo=false", "-c", "gc.auto=0"] + arguments,
                  in: repository.root, allowsFailure: allowsFailure)
    }

    /// Gives up on the repository after one command that takes too long.
    private func run(_ git: URL, _ arguments: [String], in directory: URL, allowsFailure: Bool = false) async -> Data? {
        let timeout = timeout
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.output(git, arguments, directory, timeout))
            }
        }
        guard !result.timedOut else {
            if case .open(let repository) = state { try? FileManager.default.removeItem(at: repository.store) }
            state = .unavailable
            return nil
        }
        return result.status == 0 || allowsFailure ? result.output : nil
    }

    private static func output(_ git: URL, _ arguments: [String], _ directory: URL, _ timeout: TimeInterval)
        -> (output: Data, status: Int32, timedOut: Bool) {
        let process = Process()
        process.executableURL = git
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return (Data(), -1, false) }
        let deadline = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        deadline.cancel()
        return (output, process.terminationStatus, process.terminationReason == .uncaughtSignal)
    }
}

// See docs/notes/implementation-notes.md#codex-command-changes
final class CodexCommandChanges: Sendable {
    private enum Step: Sendable {
        case turnStarted(id: String?), turnEnded
        case patched([String])
        case ran(itemID: String, turnID: String?)
    }

    private let steps: AsyncStream<Step>.Continuation
    private let work: Task<Void, Never>

    init(snapshots: RepositorySnapshots,
         report: @escaping @Sendable (_ itemID: String, [FileChange]) async -> Void) {
        let (stream, continuation) = AsyncStream.makeStream(of: Step.self)
        steps = continuation
        work = Task(priority: .utility) {
            var patched: Set<String> = []
            var runningTurnID: String?
            for await step in stream {
                switch step {
                case .turnStarted(let id):
                    patched = []
                    runningTurnID = id
                    await snapshots.begin()
                case .turnEnded:
                    runningTurnID = nil
                case .patched(let paths):
                    patched.formUnion(paths.map(Self.resolved))
                case .ran(let itemID, let turnID):
                    guard let turnID, turnID == runningTurnID else { continue }
                    let changes = await snapshots.changes().filter { !patched.contains(Self.resolved($0.path)) }
                    patched = []
                    if !changes.isEmpty { await report(itemID, changes) }
                }
            }
        }
    }

    deinit {
        steps.finish()
    }

    func note(_ method: String, _ params: JSONValue) {
        switch method {
        case "turn/started":
            steps.yield(.turnStarted(id: params["turn"]?["id"]?.stringValue))
        case "turn/completed":
            steps.yield(.turnEnded)
        case "item/completed":
            guard let item = params["item"], let id = item["id"]?.stringValue else { return }
            switch item["type"]?.stringValue {
            case "fileChange" where item["status"]?.stringValue == "completed":
                steps.yield(.patched(CodexItems.changes(item).flatMap { [$0.path, $0.movePath ?? $0.path] }))
            case "commandExecution" where !Self.onlyReads(item):
                steps.yield(.ran(itemID: id, turnID: params["turnId"]?.stringValue))
            default: break
            }
        default: break
        }
    }

    private static func onlyReads(_ item: JSONValue) -> Bool {
        guard let actions = item["commandActions"]?.arrayValue, !actions.isEmpty else { return false }
        return actions.allSatisfy { ["read", "listFiles", "search"].contains($0["type"]?.stringValue ?? "") }
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
