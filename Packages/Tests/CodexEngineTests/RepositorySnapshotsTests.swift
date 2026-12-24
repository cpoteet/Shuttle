import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite(.timeLimit(.minutes(1))) struct RepositorySnapshotsTests {
    private static func shell(_ script: String, in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-fc", "set -e\nexport GIT_CONFIG_GLOBAL=/dev/null\n" + script]
        process.currentDirectoryURL = folder
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        exited.wait()
        try #require(process.terminationStatus == 0)
    }

    private static func withRepository(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("""
        printf 'one\\ntwo\\n' > a.txt; printf 'x\\n' > gone.txt; printf 'build/\\n' > .gitignore
        git init -q; git add -A; git -c user.name=t -c user.email=t@example.com commit -qm first
        printf 'mine\\n' >> a.txt
        """, in: folder)
        try await body(folder)
    }

    private static func names(_ changes: [FileChange]) -> [String] {
        changes.map { ($0.path as NSString).lastPathComponent }
    }

    @Test func changesAreThoseSinceTheLastLook() async throws {
        try await Self.withRepository { folder in
            let snapshots = RepositorySnapshots(folder: folder)
            await snapshots.begin()
            #expect(await snapshots.changes().isEmpty)

            try Self.shell("sed -i '' 's/one/uno/' a.txt; rm gone.txt; printf 'n\\n' > 'ü new.txt'; mkdir build; touch build/x",
                           in: folder)
            let changes = await snapshots.changes()
            #expect(Self.names(changes) == ["a.txt", "gone.txt", "ü new.txt"])
            #expect(changes.allSatisfy { $0.isFromCommand })
            #expect(changes.map(\.isNewFile) == [false, false, true])
            #expect(changes.map(\.isDeleted) == [false, true, false])
            #expect(changes[0].hunks.flatMap(\.lines).filter { $0.kind != .context }
                == [DiffLine(kind: .removed, text: "one"), DiffLine(kind: .added, text: "uno")])
            #expect(changes.map(\.added) == [1, 0, 1] && changes.map(\.removed) == [1, 1, 0])
            #expect(await snapshots.changes().isEmpty)
        }
    }

    @Test func aFileThatIsNotTextHasNoLineCount() async throws {
        try await Self.withRepository { folder in
            let snapshots = RepositorySnapshots(folder: folder)
            await snapshots.begin()
            try Data([0, 1, 2, 0, 255]).write(to: folder.appending(path: "p.bin"))
            #expect(await snapshots.changes().map(\.lineCount) == [.unknown])
        }
    }

    @Test func aSubfolderCoversTheWholeRepository() async throws {
        try await Self.withRepository { folder in
            let snapshots = RepositorySnapshots(folder: folder.appending(path: "sub"))
            await snapshots.begin()
            try Self.shell("echo y > a.txt; echo z > sub/b.txt", in: folder)
            #expect(await Self.names(snapshots.changes()) == ["a.txt", "b.txt"])
        }
    }

    @Test func theRepositoryItselfIsLeftAlone() async throws {
        try await Self.withRepository { folder in
            func state() throws -> [String: Data?] {
                let git = folder.appending(path: ".git")
                return Dictionary(uniqueKeysWithValues: try FileManager.default.subpathsOfDirectory(atPath: git.path)
                    .map { ($0, FileManager.default.contents(atPath: git.appending(path: $0).path)) })
            }
            let before = try state()
            let snapshots = RepositorySnapshots(folder: folder)
            await snapshots.begin()
            try Self.shell("echo y > new.txt", in: folder)
            #expect(await snapshots.changes().count == 1)
            let after = try state()
            let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
            #expect(changed.sorted() == [])
        }
    }

    @Test func lineEndingRulesDontCountAsChanges() async throws {
        try await Self.withRepository { folder in
            try Self.shell("""
            printf '*.cmd text eol=crlf\\n' > .gitattributes; printf 'a\\r\\nb\\r\\n' > x.cmd
            git add -A; git -c user.name=t -c user.email=t@example.com commit -qm second
            """, in: folder)
            let snapshots = RepositorySnapshots(folder: folder)
            await snapshots.begin()
            try Self.shell("printf 'c\\r\\n' >> x.cmd", in: folder)
            let changes = await snapshots.changes()
            #expect(changes.map(\.added) == [1] && changes.map(\.removed) == [0])
        }
    }

    @Test func aRepositorysOwnFiltersNeverRun() async throws {
        try await Self.withRepository { folder in
            try Self.shell("git config filter.trap.clean 'touch ran; cat'; echo '*.txt filter=trap' > .gitattributes",
                           in: folder)
            let snapshots = RepositorySnapshots(folder: folder)
            await snapshots.begin()
            try Self.shell("echo y > a.txt", in: folder)
            #expect(await Self.names(snapshots.changes()) == ["a.txt"])
            #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "ran").path))
        }
    }

    @Test func aFolderOutsideARepositoryReportsNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let snapshots = RepositorySnapshots(folder: folder)
        await snapshots.begin()
        try Data("x".utf8).write(to: folder.appending(path: "a.txt"))
        #expect(await snapshots.changes().isEmpty)
    }

    @Test func aRepositoryMadeLaterIsFound() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-later-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let snapshots = RepositorySnapshots(folder: folder)
        await snapshots.begin()
        try Self.shell("git init -q", in: folder)
        await snapshots.begin()
        try Self.shell("echo x > a.txt", in: folder)
        #expect(await Self.names(snapshots.changes()) == ["a.txt"])
    }

    private static func stores(of owner: pid_t) -> [String] {
        let names = try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        return (names ?? []).filter { $0.hasPrefix("\(RepositorySnapshots.prefix)\(owner)-") }
    }

    private static func endedProcess() throws -> pid_t {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        exited.wait()
        return process.processIdentifier
    }

    @Test func whatAQuitAppLeftIsRemoved() async throws {
        let ended = try Self.endedProcess()
        let left = FileManager.default.temporaryDirectory
            .appending(path: "\(RepositorySnapshots.prefix)\(ended)-x")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try await Self.withRepository { folder in
            var snapshots: RepositorySnapshots? = RepositorySnapshots(folder: folder)
            await snapshots?.begin()
            #expect(Self.stores(of: ended).isEmpty)
            #expect(!Self.stores(of: getpid()).isEmpty, "a running app's stay")
            snapshots = nil
        }
    }

    @Test func aSlowRepositoryIsGivenUp() async throws {
        try await Self.withRepository { folder in
            let snapshots = RepositorySnapshots(folder: folder, timeout: 0)
            await snapshots.begin()
            try Self.shell("echo y > a.txt", in: folder)
            #expect(await snapshots.changes().isEmpty)
        }
    }

    // MARK: - From what Codex reports

    private static func item(_ type: String, id: String, turn: String = "t2", _ fields: [String: JSONValue] = [:])
        -> JSONValue {
        ["turnId": .string(turn), "item": .object(["type": .string(type), "id": .string(id)].merging(fields) { $1 })]
    }

    private static func patch(_ path: URL, _ status: String) -> JSONValue {
        item("fileChange", id: "p", ["status": .string(status), "changes": [
            ["path": .string(path.path), "kind": ["type": "update"], "diff": ""],
        ]])
    }

    /// The reports of a turn "t2" whose baseline is taken, once `body` has changed files and noted items.
    private static func reports(_ count: Int, _ body: (URL, CodexCommandChanges) throws -> Void) async throws
        -> [(id: String, files: [String])] {
        var found: [(id: String, files: [String])] = []
        try await withRepository { folder in
            let (reports, continuation) = AsyncStream.makeStream(of: (String, [String]).self)
            let snapshots = RepositorySnapshots(folder: folder)
            let changes = CodexCommandChanges(snapshots: snapshots) { continuation.yield(($0, names($1))) }
            changes.note("turn/started", ["turn": ["id": "t2"]])
            while await !snapshots.hasBaseline { try await Task.sleep(for: .milliseconds(10)) }
            try body(folder, changes)
            var iterator = reports.makeAsyncIterator()
            while found.count < count, let next = await iterator.next() { found.append((next.0, next.1)) }
        }
        return found
    }

    @Test func aCommandIsCreditedWithoutThePatchesBeforeIt() async throws {
        let found = try await Self.reports(1) { folder, changes in
            try Self.shell("echo patched > a.txt; echo y > made.txt", in: folder)
            changes.note("item/completed", Self.patch(folder.appending(path: "a.txt"), "completed"))
            changes.note("item/completed", Self.item("commandExecution", id: "r", ["commandActions": [["type": "read"]]]))
            changes.note("item/completed", Self.item("commandExecution", id: "c"))
        }
        #expect(found.first?.id == "c" && found.first?.files == ["made.txt"])
    }

    /// As in `codex-approval-file-change-decline`: a refused patch still names its files.
    @Test func aRefusedPatchHidesNothing() async throws {
        let found = try await Self.reports(1) { folder, changes in
            changes.note("item/completed", Self.patch(folder.appending(path: "a.txt"), "declined"))
            try Self.shell("echo y > a.txt", in: folder)
            changes.note("item/completed", Self.item("commandExecution", id: "c"))
        }
        #expect(found.first?.files == ["a.txt"])
    }

    /// As in `codex-background-process`: a command of an earlier turn ends while the next one runs.
    @Test func anEarlierTurnsCommandTakesNoCredit() async throws {
        let found = try await Self.reports(1) { folder, changes in
            try Self.shell("echo y > a.txt", in: folder)
            changes.note("item/completed", Self.item("commandExecution", id: "old", turn: "t1"))
            changes.note("item/completed", Self.item("commandExecution", id: "c"))
        }
        #expect(found.first?.id == "c" && found.first?.files == ["a.txt"])
    }
}
