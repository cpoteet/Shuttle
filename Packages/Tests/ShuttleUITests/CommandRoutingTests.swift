import ShuttleCore
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct CommandRoutingTests {
    private static func command(_ name: String, _ action: CommandAction?, aliases: [String] = [],
                                available: Bool = true) -> SlashCommand {
        SlashCommand(name: name, summary: "", argumentHint: nil, aliases: aliases, isAvailable: available,
                     action: action)
    }

    private static let commands = [
        command("pick", .chooseModel),
        command("speed", .toggleFast),
        command("modes", .openPermissionModes, available: false),
        command("list", .openCommandList, available: false),
        command("folder", .addFolder),
        command("fresh", .newSession, aliases: ["restart"]),
        command("compact", nil),
    ]

    private static func route(_ text: String) -> CommandRoute {
        CommandRouting.route(text, in: commands)
    }

    @Test func modelPickerCommandAloneOpensThePicker() {
        #expect(Self.route("/pick") == .openModelPicker)
    }

    @Test func modelPickerCommandWithANameSetsIt() {
        #expect(Self.route("/pick sonnet") == .setModel("sonnet"))
        #expect(Self.route("/pick  sonnet ") == .setModel("sonnet"))
        #expect(Self.route("  /pick opus[1m]\n") == .setModel("opus[1m]"))
    }

    @Test func fastCommandAloneToggles() {
        #expect(Self.route("/speed") == .toggleFast)
        #expect(Self.route("/speed ") == .toggleFast)
    }

    @Test func fastCommandWithAnArgumentIsSent() {
        #expect(Self.route("/speed on") == .send)
    }

    @Test func unavailableCommandsStillRoute() {
        #expect(Self.route("/modes") == .openPermissionModes)
        #expect(Self.route("/list") == .openCommandList)
        #expect(Self.route("/list model") == .openCommandList)
    }

    @Test func folderAndNewSessionRouteOnTheNameAlone() {
        #expect(Self.route("/folder") == .addFolder)
        #expect(Self.route("/folder ../other") == .addFolder)
        #expect(Self.route("/fresh") == .newSession)
        #expect(Self.route("/fresh everything") == .newSession)
    }

    @Test func aliasesRouteLikeTheirCommand() {
        #expect(Self.route("/restart") == .newSession)
    }

    @Test func everythingElseIsSent() {
        #expect(Self.route("/compact focus on tests") == .send)
        #expect(Self.route("/clear") == .send)
        #expect(Self.route("/model") == .send)
        #expect(Self.route("/picks") == .send)
        #expect(Self.route("pick") == .send)
        #expect(Self.route("Please run /pick") == .send)
        #expect(Self.route("") == .send)
    }

    @Test func aReportedMCPCommandOpensTheListToo() {
        let reported = ClaudeInitialize.commands(named: ["mcp"], over: [], synced: [])
        #expect(CommandRouting.route("/mcp", in: reported) == .openToolServers)
    }

    @Test func theEngineCatalogsRouteItsOwnCommands() {
        let expected: [String: CommandRoute] = [
            "/model": .openModelPicker, "/model sonnet": .setModel("sonnet"), "/fast": .toggleFast,
            "/fast on": .send, "/permissions": .openPermissionModes, "/help": .openCommandList,
            "/add-dir": .addFolder, "/clear": .newSession, "/context": .send,
            "/mcp": .openToolServers, "/mcp list": .openToolServers,
        ]
        for (text, route) in expected {
            #expect(CommandRouting.route(text, in: ClaudeBundledCatalog.catalog.commands) == route, "\(text)")
        }
    }
}
