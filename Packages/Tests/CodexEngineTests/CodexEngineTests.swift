import AppKit
import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

@Suite struct CodexEngineTests {
    static let folder = URL(fileURLWithPath: "/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/p6b-hist-a")
    static let home = URL(fileURLWithPath: "/tmp/shuttle-codex-home", isDirectory: true)

    /// `initialize` and its answer, then the capture's lines in `range` (from 1).
    static func capture(_ name: String, _ range: ClosedRange<Int>) throws -> ReplayTransport {
        let opening = Array(try FixtureReplay.load("codex-archive-delete")[0..<3])
        return ReplayTransport(opening + (try FixtureReplay.load(name))[(range.lowerBound - 1)...(range.upperBound - 1)])
    }

    static func engine(_ transport: any CodexTransport) -> CodexEngine {
        CodexEngine(codexHome: home, transport: { _ in transport })
    }

    static func methods(_ written: [JSONValue]) -> [String] { written.compactMap { $0["method"]?.stringValue } }

    // MARK: - Listing, history and deleting

    @Test func sessionsListByFolderNewestFirst() async throws {
        let transport = try Self.capture("codex-thread-list-by-cwd", 22...23)
        let sessions = try await Self.engine(transport).sessions(in: Self.folder)

        #expect(sessions.map(\.id) == ["01a29538-9728-7da2-8a01-98eafdef96c1", "01a29538-783f-7731-a002-7979d7477435"])
        #expect(sessions.map(\.updatedAt) == [1_797_799_845, 1_797_799_843].map(Date.init(timeIntervalSince1970:)))
        #expect(sessions.first?.title == "Reply with the single word pong. Do not run any tools.")
        #expect(sessions.allSatisfy { $0.engine == .codex && $0.folder == Self.folder })
        let written = await transport.written
        #expect(Self.methods(written) == ["initialize", "initialized", "thread/list"])
        #expect(written.last?["params"] == ["cwd": [.string(Self.folder.path)], "sortKey": "updated_at", "limit": 100])
    }

    @Test func aNamedThreadShowsItsName() async throws {
        let transport = ScriptedTransport { method, _ in
            guard method == "thread/list" else { return ["result": [:]] }
            return ["result": ["data": [
                ["id": "a", "name": "My name", "preview": "the message", "updatedAt": 2,
                 "cwd": .string(Self.folder.path)],
                ["id": "b", "name": nil, "preview": "first line\nsecond line", "updatedAt": 1,
                 "cwd": .string(Self.folder.path)],
                ["id": "c", "name": nil, "preview": "", "updatedAt": 0, "cwd": .string(Self.folder.path)],
                ["id": "d", "name": " \n", "preview": "words", "updatedAt": 0, "cwd": .string(Self.folder.path)],
            ]]]
        }
        let sessions = try await Self.engine(transport).sessions(in: Self.folder)
        #expect(sessions.map(\.title) == ["My name", "first line", "New session", "words"])
        #expect(sessions.map(\.hasTitle) == [true, false, false, false])
    }

    /// As recorded with Codex 0.180.0: a revert starts a second file for the thread, and the list has both.
    @Test func aRevertedThreadIsListedOnceWithItsNewestTime() async throws {
        let transport = ScriptedTransport { method, _ in
            guard method == "thread/list" else { return ["result": [:]] }
            return ["result": ["data": [
                ["id": "reverted", "name": nil, "preview": "delta", "updatedAt": 1_798_390_438,
                 "cwd": .string(Self.folder.path)],
                ["id": "other", "name": nil, "preview": "other", "updatedAt": 1_798_390_437,
                 "cwd": .string(Self.folder.path)],
                ["id": "reverted", "name": nil, "preview": "alpha", "updatedAt": 1_798_390_436,
                 "cwd": .string(Self.folder.path)],
            ]]]
        }
        let sessions = try await Self.engine(transport).sessions(in: Self.folder)
        #expect(sessions.map(\.id) == ["reverted", "other"])
        #expect(sessions.map(\.title) == ["alpha", "other"])
        #expect(sessions.first?.updatedAt == Date(timeIntervalSince1970: 1_798_390_438))
    }

    private static let runs = "/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/p7b-list-"

    @Test func oneListingForManyFolders() async throws {
        let transport = try Self.capture("codex-p7-thread-list-many-cwds", 4...5)
        let folders = ["a", "b", "c", "gone"].map { URL(fileURLWithPath: Self.runs + $0) }
        let sessions = try await Self.engine(transport).sessions(in: folders)

        let written = await transport.written
        #expect(Self.methods(written) == ["initialize", "initialized", "thread/list"])
        #expect(written.last?["params"]
            == ["cwd": .array(folders.map { .string($0.path) }), "sortKey": "updated_at", "limit": 100])
        let found = Dictionary(grouping: sessions, by: \.folder).mapValues { $0.map { String($0.id.suffix(6)) } }
        // The capture's seventh thread was started through a link that no longer exists.
        #expect(found == [folders[0]: ["7bc867", "4bb21b"], folders[1]: ["a3e6f8", "781566"],
                          folders[2]: ["70efed"], folders[3]: ["f122a8"]])
    }

    @Test func symlinkedFolderGetsItsThreads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-list-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let (real, link, other) = (root.appendingPathComponent("real"), root.appendingPathComponent("link"),
                                   root.appendingPathComponent("other"))
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let transport = ScriptedTransport { method, _ in
            guard method == "thread/list" else { return ["result": [:]] }
            return ["result": ["data": [
                ["id": "through-link", "updatedAt": 3, "cwd": .string(link.path)],
                ["id": "through-real", "updatedAt": 2, "cwd": .string(real.path)],
                ["id": "elsewhere", "updatedAt": 1, "cwd": .string(root.path)],
                ["id": "nowhere", "updatedAt": 0],
            ]]]
        }
        let slashed = URL(fileURLWithPath: real.path + "/", isDirectory: true)
        let sessions = try await Self.engine(transport).sessions(in: [slashed, link, other])
        #expect(sessions.map(\.id) == ["through-link", "through-real", "through-link", "through-real"])
        #expect(sessions.map(\.folder) == [slashed, slashed, link, link])
    }

    @Test func failedListingThrows() async throws {
        let transport = ScriptedTransport { method, params in
            guard method == "thread/list" else { return ["result": [:]] }
            return params["cursor"] == nil
                ? ["result": ["data": [["id": "a", "cwd": .string(Self.folder.path)]], "nextCursor": "2"]]
                : ["error": ["code": -32600, "message": "no"]]
        }
        await #expect(throws: CodexError.rejected(code: -32600, message: "no")) {
            _ = try await Self.engine(transport).sessions(in: [Self.folder])
        }
    }

    @Test func noFoldersNoCall() async throws {
        let transport = ScriptedTransport { _, _ in ["result": ["data": []]] }
        #expect(try await Self.engine(transport).sessions(in: [URL]()).isEmpty)
        #expect(await transport.written.isEmpty)
    }

    @Test func historyUsesFullTurns() async throws {
        let transport = try Self.capture("codex-thread-read", 11...12)
        let id = "01a29538-783f-7731-a002-7979d7477435"
        let entries = try await Self.engine(transport).history(of: id, in: Self.folder)

        #expect(await transport.written.last == [
            "id": 2, "method": "thread/turns/list",
            "params": ["threadId": .string(id), "itemsView": "full", "sortDirection": "asc"],
        ])
        let turns = try MapperHarness.result("codex-thread-read", line: 12)["data"]?.arrayValue ?? []
        #expect(entries == CodexEventMapper.historyEntries(turns: turns))
        #expect(entries.filter { if case .userMessage = $0 { true } else { false } }.count == 2)
        #expect(entries.contains { if case .event(let event) = $0 { event.toolCall != nil } else { false } })
    }

    @Test func aSubagentsConversationIsATranscript() async throws {
        let transport = try Self.capture("codex-thread-read", 11...12)
        let entries = try await Self.engine(transport).transcript(.conversation("child"))
        #expect(!entries.isEmpty)
        #expect(await transport.written.last?["params"]?["threadId"] == "child")
        await #expect(throws: CodexError.noTranscript) {
            _ = try await Self.engine(transport).transcript(.log(URL(fileURLWithPath: "/tmp/a.log")))
        }
    }

    @Test func deleteArchives() async throws {
        let transport = ReplayTransport(try FixtureReplay.load("codex-archive-delete"))
        let id = "01a2953a-16a4-75b0-96ef-375d984b3473"
        try await Self.engine(transport).deleteSession(id, in: Self.folder)
        let written = await transport.written
        #expect(Self.methods(written) == ["initialize", "initialized", "thread/archive"])
        #expect(written.last?["params"] == ["threadId": .string(id)])
    }

    // MARK: - Catalog

    private static func catalogAnswers(without missing: String? = nil) throws -> ScriptedTransport.Answer {
        let results: [String: JSONValue] = [
            "initialize": [:],
            "model/list": try MapperHarness.result("codex-model-list", line: 5),
            "skills/list": try MapperHarness.result("codex-skills", line: 5),
            "permissionProfile/list": try MapperHarness.result("codex-permission-profiles-and-modes", line: 6),
            "collaborationMode/list": try MapperHarness.result("codex-permission-profiles-and-modes", line: 8),
            "config/read": ["config": ["model": "secret", "sandbox_workspace_write": ["network_access": true]]],
        ]
        return { method, _ in
            guard method != missing, let result = results[method] else {
                return ["error": ["code": -32600, "message": "not available"]]
            }
            return ["result": result]
        }
    }

    @Test func catalogIsTheLiveSessionsCatalog() async throws {
        let transport = ScriptedTransport(answer: try Self.catalogAnswers())
        let catalog = try await Self.engine(transport).catalog(in: Self.folder)
        let harness = try await CodexSessionHarness.open()
        _ = await harness.log.wait { $0.contains { if case .catalog = $0 { true } else { false } } }
        let live = await harness.log.events.compactMap { if case .catalog(let catalog) = $0 { catalog } else { nil } }.first
        #expect(catalog == live)
        #expect(catalog.commands.count > CodexCatalog.commandTable.count)
        #expect(catalog.permissionModes.first { $0.id == CodexModes.workspace }?.summary
            == "Edits files in the workspace and uses the internet; asks before edits outside it")
        let written = await transport.written
        #expect(written.first { $0["method"] == "config/read" }?["params"] == ["cwd": .string(Self.folder.path)])
        #expect(written.first { $0["method"] == "skills/list" }?["params"] == ["cwds": [.string(Self.folder.path)]])
        await harness.session.close()
    }

    @Test(arguments: ["model/list", "skills/list"])
    func catalogThrowsWhenModelsOrCommandsAreMissing(_ method: String) async throws {
        let transport = ScriptedTransport(answer: try Self.catalogAnswers(without: method))
        await #expect(throws: CodexError.catalogUnavailable) {
            _ = try await Self.engine(transport).catalog(in: Self.folder)
        }
    }

    @Test func anUnreadConfigKeepsTheDefaultWording() async throws {
        let transport = ScriptedTransport(answer: try Self.catalogAnswers(without: "config/read"))
        let catalog = try await Self.engine(transport).catalog(in: Self.folder)
        #expect(catalog.permissionModes == CodexModes.options(profiles: nil, collaborationModes: nil))
    }

    // MARK: - The utility connection

    @Test func utilityNeverResumes() async throws {
        let catalog = try Self.catalogAnswers()
        let transport = ScriptedTransport { method, params in
            method.hasPrefix("thread/") ? ["result": ["data": []]] : catalog(method, params)
        }
        let engine = Self.engine(transport)
        _ = try await engine.sessions(in: Self.folder)
        _ = try await engine.history(of: "a", in: Self.folder)
        _ = try await engine.transcript(.conversation("b"))
        _ = try await engine.catalog(in: Self.folder)
        _ = await engine.resumeSettings(of: "a", in: Self.folder)
        try await engine.deleteSession("a", in: Self.folder)
        let used = Self.methods(await transport.written)
        #expect(Set(used) == ["initialize", "initialized", "thread/list", "thread/turns/list", "thread/archive",
                              "thread/read",
                              "model/list", "skills/list", "permissionProfile/list", "collaborationMode/list",
                              "config/read"])
        #expect(used.filter { $0 == "initialize" }.count == 1)
    }

    /// Hands out a new server per connection and keeps them.
    private final class Servers: Sendable {
        private let made = Mutex<[ScriptedTransport]>([])
        var all: [ScriptedTransport] { made.withLock { $0 } }

        func next() -> ScriptedTransport {
            let server = ScriptedTransport { _, _ in ["result": ["data": []]] }
            made.withLock { $0.append(server) }
            return server
        }
    }

    private static func closes(_ server: ScriptedTransport) async -> Bool {
        for _ in 0..<500 {
            if (try? await server.write(Data("{}".utf8))) == nil { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func concurrentCallsShareOneConnection() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, transport: { _ in servers.next() })
        async let first = engine.sessions(in: Self.folder)
        async let second = engine.sessions(in: Self.folder)
        async let third = engine.history(of: "a", in: Self.folder)
        _ = try await (first, second, third)
        #expect(servers.all.count == 1)
    }

    @Test func anUnusedConnectionClosesAndTheNextCallStartsAnother() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, idleLimit: .milliseconds(50), transport: { _ in servers.next() })
        _ = try await engine.history(of: "a", in: Self.folder)
        #expect(await Self.closes(servers.all[0]))
        _ = try await engine.history(of: "a", in: Self.folder)
        #expect(servers.all.count == 2)
    }

    @Test func anEndedConnectionIsReplaced() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, transport: { _ in servers.next() })
        _ = try await engine.history(of: "a", in: Self.folder)
        await servers.all[0].end()
        try await Task.sleep(for: .milliseconds(100))
        _ = try await engine.history(of: "a", in: Self.folder)
        #expect(servers.all.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func afterAChangeTheNextCallOpensANewConnection() async throws {
        let old = ScriptedTransport { method, _ in method == "initialize" ? ["result": [:]] : nil }
        let new = ScriptedTransport { _, _ in ["result": ["data": []]] }
        let unused = Mutex([old, new])
        let engine = CodexEngine(codexHome: Self.home, idleLimit: .milliseconds(20),
                                 transport: { _ in unused.withLock { $0.removeFirst() } })
        let running = Task { try await engine.sessions(in: Self.folder) }
        #expect(await old.waitForWrites(3) != nil)

        await engine.cliChanged()
        #expect(try await engine.sessions(in: Self.folder).isEmpty)
        #expect(Self.methods(await new.written) == ["initialize", "initialized", "thread/list"])
        #expect(await Self.closes(new))

        try await old.write(Data("{}".utf8))
        old.send(["id": 2, "result": ["data": [["id": "a", "cwd": .string(Self.folder.path)]]]])
        #expect(try await running.value.map(\.id) == ["a"])
        #expect(await Self.closes(old))
    }

    @Test func aChangeClosesAnUnusedConnectionAtOnce() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, transport: { _ in servers.next() })
        await engine.cliChanged()
        #expect(servers.all.isEmpty)
        _ = try await engine.history(of: "a", in: Self.folder)
        await engine.cliChanged()
        #expect(await Self.closes(servers.all[0]))
        _ = try await engine.history(of: "a", in: Self.folder)
        #expect(servers.all.count == 2)
    }

    /// A call that waits for the old server's start still runs there.
    @Test(.timeLimit(.minutes(1)))
    func aChangeWhileTheServerStartsLosesNoCall() async throws {
        let old = ScriptedTransport { method, _ in method == "initialize" ? nil : ["result": ["data": []]] }
        let engine = Self.engine(old)
        let calls = (0..<2).map { _ in Task { try await engine.sessions(in: Self.folder) } }
        #expect(await old.waitForWrites(1) != nil)
        try await Task.sleep(for: .milliseconds(50))
        await engine.cliChanged()
        old.send(["id": 1, "result": [:]])
        for call in calls { #expect(try await call.value.isEmpty) }
        #expect(await Self.closes(old))
    }

    /// A call that joins an open, unused connection keeps it; the rounds let the change land at any point of the call.
    @Test(.timeLimit(.minutes(1)))
    func aChangeNeverCutsOffACallThatIsStarting() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, transport: { _ in servers.next() })
        for _ in 0..<300 {
            _ = try await engine.history(of: "a", in: Self.folder)
            async let joining = engine.history(of: "a", in: Self.folder)
            async let change: Void = engine.cliChanged()
            _ = try await (joining, change)
        }
    }

    @Test func theConnectionEndsWithTheEngine() async throws {
        let ended = Mutex(false)
        do {
            let server = ScriptedTransport { _, _ in ["result": ["data": []]] }
            let engine = CodexEngine(codexHome: Self.home, transport: { _ in
                TerminationProbe(server) { ended.withLock { $0 = true } }
            })
            _ = try await engine.history(of: "a", in: Self.folder)
        }
        for _ in 0..<500 where !ended.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended.withLock { $0 })
    }

    private struct TerminationProbe: CodexTransport {
        let base: ScriptedTransport
        let onTerminate: @Sendable () -> Void

        init(_ base: ScriptedTransport, onTerminate: @escaping @Sendable () -> Void) {
            self.base = base
            self.onTerminate = onTerminate
        }

        var lines: AsyncStream<Data> { base.lines }
        func write(_ line: Data) async throws { try await base.write(line) }
        func close() async { await base.close() }
        func terminateNow() {
            onTerminate()
            base.terminateNow()
        }
        func exitStatus() async -> (exitCode: Int32, stderrTail: String) { await base.exitStatus() }
    }

    // MARK: - Descriptor and opening

    @MainActor @Test func withoutAFolderTheModeMenuHasReadOnlyAndPlan() {
        let engine = CodexEngine(codexHome: Self.home)
        let start = engine.descriptor.capabilities.noFolderModes.first
        let custom: JSONValue = ["data": [["id": ":read-only", "allowed": true], ["id": ":workspace", "allowed": true],
                                          ["id": "mine", "allowed": true]]]
        let reported = CodexCatalog.catalog(models: .array([]), skills: nil, profiles: custom)
        #expect(reported.permissionModes.contains { $0.name == "mine" })
        for catalog in [engine.descriptor.bundledCatalog, reported] {
            func modes(hasNoFolder: Bool) -> [PermissionModeOption] {
                SessionController(engine: engine, request: SessionRequest(
                    folder: Self.folder, permissionMode: start, hasNoFolder: hasNoFolder)).permissionModes(in: catalog)
            }
            #expect(modes(hasNoFolder: true).map(\.name) == ["Read only", "Plan"])
            #expect(modes(hasNoFolder: true).first?.id == start)
            #expect(modes(hasNoFolder: false).count > 2)
        }
    }

    @Test func theLogoCanBeRead() throws {
        let image = try #require(NSImage(data: Data(CodexLogo.logo.svg.utf8)))
        #expect(image.isValid && image.size.width == image.size.height && image.size.width > 0)
    }

    @Test func descriptorFlags() {
        let engine = CodexEngine(codexHome: Self.home)
        let descriptor = engine.descriptor
        let capabilities = descriptor.capabilities
        #expect(descriptor.id == EngineID(rawValue: "codex"))
        #expect(descriptor.displayName == "Codex")
        #expect(descriptor.cliName == "codex")
        #expect(descriptor.usagePageURL == nil)
        #expect(descriptor.logo == CodexLogo.logo)
        #expect(descriptor.deletedHistoryNote == "It is archived in Codex, where it can be restored.")
        #expect(descriptor.bundledCatalog.current.isEmpty && descriptor.bundledCatalog.more.isEmpty)
        #expect(descriptor.bundledCatalog.commands == CodexCatalog.commandTable)
        #expect([capabilities.acceptsInputMidTurn, capabilities.canInterrupt, capabilities.canStopTasks,
                 capabilities.changesModelInPlace, capabilities.changesEffortInPlace,
                 capabilities.supportsFastMode, capabilities.addsFoldersInPlace, capabilities.reportsBackgroundTasks,
                 capabilities.reportsPlanUsage, capabilities.assignsSessionIDs].allSatisfy { $0 })
        #expect(capabilities.attachmentKinds == [.image])
        #expect(capabilities.permissionModes.map(\.name)
            == ["Read only", "Workspace", "Auto-review", "Full access", "Plan"])
        #expect(engine.historyDirectories(for: Self.folder).map(\.path)
            == [Self.home.path + "/sessions", Self.home.path + "/archived_sessions"])
    }

    private struct NoShell: ShellRunner {
        func run(_ command: String) async throws -> String { throw CocoaError(.fileNoSuchFile) }
    }

    @Test func aMissingCodexFailsOnlyItsOwnCalls() async throws {
        let engine = CodexEngine(locator: CLILocator(shell: NoShell(), homebrewPrefixes: []), codexHome: Self.home)
        #expect(await engine.availability() == .missing(cliName: "codex"))
        #expect(try await engine.sessions(in: [URL]()).isEmpty)
        await #expect(throws: CodexError.cliMissing) { _ = try await engine.sessions(in: Self.folder) }
        await #expect(throws: CodexError.cliMissing) { _ = try await engine.catalog(in: Self.folder) }
        await #expect(throws: CodexError.cliMissing) { _ = try await engine.open(SessionRequest(folder: Self.folder)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func installationDescribesTheCLIInUse() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        try "#!/bin/sh\necho \"codex-cli 0.179.0\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let locator = CLILocator(shell: NoShell(), homebrewPrefixes: [])

        let engine = CodexEngine(locator: locator, executableOverride: script, codexHome: Self.home)
        let installation = try #require(await engine.installation())
        #expect(installation.productName == "Codex")
        #expect(installation.version?.description == "0.179.0")
        #expect(installation.source == nil)
        #expect(await CodexEngine(locator: locator, codexHome: Self.home).installation() == nil)
    }

    @Test func openStartsAThreadOfItsOwn() async throws {
        let transport = ScriptedTransport { method, _ in
            method == "thread/start" ? ["result": CodexSessionHarness.threadAnswer()] : ["result": [:]]
        }
        let folder = Mutex<URL?>(nil)
        let engine = CodexEngine(codexHome: Self.home, transport: { url in
            folder.withLock { $0 = url }
            return transport
        })
        let session = try await engine.open(SessionRequest(folder: Self.folder))
        #expect(session is CodexLiveSession)
        #expect(folder.withLock { $0 } == Self.folder)
        #expect(Self.methods(await transport.written).filter { $0 == "initialize" }.count == 1)
        await session.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionsTitleGetsAServerOfItsOwn() async throws {
        let answer: ScriptedTransport.Answer = { method, _ in
            method == "thread/start" ? ["result": CodexSessionHarness.threadAnswer(["isolatedDynamicTools": true])]
                : ["result": [:]]
        }
        let started = Mutex<[(folder: URL, server: ScriptedTransport)]>([])
        let engine = CodexEngine(codexHome: Self.home, transport: { url in
            let server = ScriptedTransport(answer: answer)
            started.withLock { $0.append((url, server)) }
            return server
        })
        let session = try await engine.open(SessionRequest(folder: Self.folder))
        let title = Task { try await session.makeTitle(for: "hello") }
        for _ in 0..<500 where started.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let servers = started.withLock { $0 }
        #expect(servers.map(\.folder) == [Self.folder, FileManager.default.homeDirectoryForCurrentUser])
        let server = try #require(servers.last?.server)
        let written = try #require(await server.waitForWrites(4))
        #expect(Self.methods(written) == ["initialize", "initialized", "thread/start", "turn/start"])
        title.cancel()
        #expect(await Self.closes(server))
        await #expect(throws: (any Error).self) { _ = try await title.value }
        await session.close()
    }

    // See docs/notes/implementation-notes.md#codex-checklist
    @Test(arguments: [nil, CodexSessionHarness.threadID] as [String?])
    func everyThreadOpensWithThePlanToolOn(_ resumed: String?) async throws {
        let request = SessionRequest(folder: URL(fileURLWithPath: CodexSessionHarness.folder), resumeSessionID: resumed)
        let harness = try await CodexSessionHarness.open(request)
        let method = resumed == nil ? "thread/start" : "thread/resume"
        let opening = try #require(await harness.transport.written.first { $0["method"]?.stringValue == method })
        #expect(opening["params"]?["config"] == ["tools": ["update_plan": ["enabled": true]]])
        await harness.session.close()
    }

    @Test func theChecklistInstructionIsTheTestedOne() {
        #expect(CodexInstructions.everySession
            == AgentInstructions.everySession + "\n\n" + CodexInstructions.checklist)
        #expect(CodexInstructions.checklist == """
            The app shows your plan as a checklist beside the conversation, and the user follows your progress \
            there, so keeping it is part of the work. Every request that edits files, runs more than one command or \
            reads more than one file gets a plan, made with update_plan before the work starts, also when you only \
            look something up and also when one command could do it all. Only conversation and an answer that takes \
            a single look at one file get none. Give each step a short title; if you must look around first, make \
            that the first step and add the rest once you know them. Mark a step in_progress when you begin it and \
            completed as soon as it is done, never all at the end. When a new request comes, replace the plan with \
            one for it. The plan only tracks the work and changes nothing about how you do it: when the user asks \
            for a sub-agent, start one. In Plan mode, make none.
            """)
    }

    @Test func theServersEnvironmentIsTheUsersOwn() {
        let host = ["PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_X": "1", "ANTHROPIC_BASE_URL": "x", "MCP_A": "1",
                    "CODEX_SANDBOX": "1", "CODEX_HOME": "/elsewhere", "OPENAI_API_KEY": "x", "LANG": "en"]
        #expect(CodexEngine.serverEnvironment(host, codexHome: CodexEngine.userCodexHome) == ["PATH": "/bin", "LANG": "en"])
        #expect(CodexEngine.serverEnvironment(host, codexHome: Self.home)
            == ["PATH": "/bin", "LANG": "en", "CODEX_HOME": Self.home.path])
    }

    /// The server isn't kept for a listing nobody waits for.
    @Test func aListingLeavesTheServerForAMomentOnly() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, idleLimit: .seconds(30), backgroundIdleLimit: .milliseconds(20),
                                 transport: { _ in servers.next() })
        _ = try await engine.sessions(in: Self.folder)
        #expect(await Self.closes(servers.all[0]))
    }

    @Test func aListingDoesNotCutShortWhatAnotherCallKeeps() async throws {
        let servers = Servers()
        let engine = CodexEngine(codexHome: Self.home, idleLimit: .seconds(30), backgroundIdleLimit: .milliseconds(20),
                                 transport: { _ in servers.next() })
        _ = try await engine.history(of: "a", in: Self.folder)
        _ = try await engine.sessions(in: Self.folder)
        try await Task.sleep(for: .milliseconds(200))
        _ = try await engine.history(of: "a", in: Self.folder)
        #expect(servers.all.count == 1)
    }
}
