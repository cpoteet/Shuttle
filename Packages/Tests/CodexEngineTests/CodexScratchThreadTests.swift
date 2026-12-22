import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexScratchThreadTests {
    private static let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    /// A server that answers `thread/start` with `reply` and every other request with an empty result.
    private static func transport(_ reply: [String: JSONValue]) -> ScriptedTransport {
        ScriptedTransport { method, _ in method == "thread/start" ? reply : ["result": [:]] }
    }

    private static func scratch(_ transport: ScriptedTransport) -> CodexScratchThread {
        CodexScratchThread { CodexConnection(transport: transport) }
    }

    private static func answer(_ overrides: [String: JSONValue]) -> [String: JSONValue] {
        ["result": CodexSessionHarness.threadAnswer(overrides)]
    }

    private static func isClosed(_ transport: ScriptedTransport) async -> Bool {
        do {
            try await transport.write(Data("{}".utf8))
            return false
        } catch {
            return true
        }
    }

    @Test func theThreadIsThrowaway() {
        #expect(CodexScratchThread.startParams(folder: Self.home, model: nil)
            == ["cwd": "/Users/someone", "ephemeral": true])
        #expect(CodexScratchThread.startParams(folder: Self.home, model: "gpt-6-luna")
            == ["cwd": "/Users/someone", "ephemeral": true, "model": "gpt-6-luna"])
    }

    @Test(.timeLimit(.minutes(1)))
    func defaultsComeFromAThrowawayThread() async throws {
        let transport = Self.transport(Self.answer(["approvalPolicy": "never",
                                                    "sandbox": ["type": "dangerFullAccess"]]))
        let defaults = try await Self.scratch(transport).defaultsInEffect(model: "gpt-6.3-astra")
        #expect(defaults == SessionDefaults(model: "gpt-6.3-astra", effort: "medium", permissionMode: "full-access",
                                            fastMode: false))
        let written = await transport.written
        #expect(CodexEngineTests.methods(written) == ["initialize", "initialized", "thread/start"])
        let folder = FileManager.default.homeDirectoryForCurrentUser
        #expect(written.last?["params"] == CodexScratchThread.startParams(folder: folder, model: "gpt-6.3-astra"))
        #expect(written.last?["params"]?["ephemeral"] == true)
        #expect(await Self.isClosed(transport))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [("default", false), ("priority", true), ("fast", true), (nil, false)])
    func theTierSaysWhetherFastIsOn(tier: String?, isFast: Bool) async throws {
        let transport = Self.transport(Self.answer(["serviceTier": tier.map(JSONValue.string) ?? .null]))
        #expect(try await Self.scratch(transport).defaultsInEffect(model: nil).fastMode == isFast)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerWithoutASandboxNamesNoMode() async throws {
        let transport = Self.transport(["result": ["model": "gpt-6.3-astra", "reasoningEffort": nil]])
        #expect(try await Self.scratch(transport).defaultsInEffect(model: nil)
            == SessionDefaults(model: "gpt-6.3-astra", fastMode: false))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRejectionClosesTheConnection() async throws {
        let transport = Self.transport(["error": ["code": -32600, "message": "no"]])
        await #expect(throws: CodexError.rejected(code: -32600, message: "no")) {
            _ = try await Self.scratch(transport).defaultsInEffect(model: nil)
        }
        #expect(await Self.isClosed(transport))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingClosesTheConnectionAtOnce() async throws {
        let transport = Self.transport([:])
        let reading = Task { try await Self.scratch(transport).defaultsInEffect(model: nil) }
        #expect(await transport.waitForWrites(3) != nil)
        let cancelled = ContinuousClock.now
        reading.cancel()
        await #expect(throws: (any Error).self) { _ = try await reading.value }
        #expect(ContinuousClock.now - cancelled < .seconds(5))
        #expect(await Self.isClosed(transport))
    }

    @Test(.timeLimit(.minutes(1)))
    func theEngineGivesNothingWhenTheReadingFails() async throws {
        let failing = CodexEngineTests.engine(Self.transport(["error": ["code": 1, "message": "no"]]))
        #expect(await failing.defaultsInEffect(model: nil) == nil)
        let missing = CodexEngine(codexHome: CodexEngineTests.home, transport: { _ in throw CodexError.cliMissing })
        #expect(await missing.defaultsInEffect(model: nil) == nil)
        let working = CodexEngineTests.engine(Self.transport(Self.answer([:])))
        #expect(await working.defaultsInEffect(model: nil)
            == SessionDefaults(model: "gpt-6.3-astra", effort: "medium", permissionMode: "read-only", fastMode: false))
    }

    // MARK: - Titles

    private static func model(_ id: String, efforts: [String] = ["low", "medium"], isDefault: Bool = false)
        -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: id, effortLevels: efforts, supportsFast: false,
                    isRecommended: isDefault)
    }

    @Test func theSmallModelWritesTitles() {
        let standard = Self.model("gpt-6.3-astra", isDefault: true)
        let old = Self.model("gpt-5.9-luna")
        let small = Self.model("gpt-6-luna")
        #expect(CodexScratchThread.titleModel(among: [standard, old, small]) == ("gpt-6-luna", "low"))
        #expect(CodexScratchThread.titleModel(among: [small, old, standard]) == ("gpt-6-luna", "low"))
        let slow = Self.model("gpt-6.1-luna", efforts: ["medium", "high"])
        #expect(CodexScratchThread.titleModel(among: [small, slow]) == ("gpt-6.1-luna", nil))
        let other = Self.model("gpt-6-luna-max")
        #expect(CodexScratchThread.titleModel(among: [other, standard]) == ("gpt-6.3-astra", "low"))
        #expect(CodexScratchThread.titleModel(among: [other]) == (nil, nil))
        #expect(CodexScratchThread.titleModel(among: []) == (nil, nil))
    }

    @Test(arguments: [
        ("Fix the login page", "Fix the login page"),
        ("\n  \n Fix the login page \nBecause it is broken.", "Fix the login page"),
        ("Fix the login page.", "Fix the login page"),
        ("\"Fix the login page.\"", "Fix the login page"),
        ("“Fix the login page”.", "Fix the login page"),
        ("„Anmeldeseite reparieren“", "Anmeldeseite reparieren"),
        ("«Réparer la page»", "Réparer la page"),
        ("Rename \"foo\"", "Rename \"foo\""),
        ("\"foo\" and \"bar\"", "\"foo\" and \"bar\""),
        ("Is Swift 6.2 out?", "Is Swift 6.2 out?"),
        ("", nil), (" \n\t\n", nil), ("\"\"", nil), ("\" \"", nil), (".", nil), ("\"", "\""),
    ] as [(String, String?)])
    func aReplyBecomesATitle(reply: String, title: String?) {
        #expect(CodexScratchThread.cleaned(reply) == title)
    }

    @Test func aTitleHasAtMost80Characters() {
        #expect(CodexScratchThread.cleaned(String(repeating: "é", count: 200)) == String(repeating: "é", count: 80))
        let words = String(repeating: "a", count: 79) + " bcd"
        #expect(CodexScratchThread.cleaned(words) == String(repeating: "a", count: 79))
    }

    @Test func aTitleHasTwentySeconds() {
        #expect(CodexScratchThread { throw CodexError.cliMissing }.titleLimit == .seconds(20))
    }

    @Test func aBlankMessageAsksNobody() async throws {
        let scratch = CodexScratchThread { throw CodexError.cliMissing }
        #expect(try await scratch.title(for: " \n", models: []) == nil)
        await #expect(throws: CodexError.cliMissing) { _ = try await scratch.title(for: "hello", models: []) }
    }
}
