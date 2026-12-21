import ShuttleCore
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct SlashCompletionTests {
    private static func command(_ name: String, aliases: [String] = [], available: Bool = true) -> SlashCommand {
        SlashCommand(name: name, summary: name, argumentHint: nil, aliases: aliases, isAvailable: available)
    }

    private static let bundled = ReportedClaudeCatalog.catalog.commands

    private static func names(_ text: String, in commands: [SlashCommand] = bundled) -> [String] {
        SlashCompletion.matches(text, in: commands).map(\.name)
    }

    @Test func slashListsAvailableCommands() {
        let commands = [Self.command("compact"), Self.command("help", available: false), Self.command("usage")]
        #expect(Self.names("/", in: commands) == ["compact", "usage"])
    }

    @Test func slashAloneIsCappedAtEight() {
        let available = Self.bundled.filter(\.isAvailable).map(\.name)
        #expect(available.count > 8)
        #expect(Self.names("/") == Array(available.prefix(8)))
    }

    @Test func prefixMatchesComeInCatalogOrder() {
        #expect(Self.names("/co").prefix(3) == ["compact", "context", "config"])
    }

    @Test func prefixMatchesComeBeforeSubstringMatches() {
        let commands = [Self.command("reconnect"), Self.command("onboard")]
        #expect(Self.names("/on", in: commands) == ["onboard", "reconnect"])
    }

    @Test func textWithASpaceListsNothing() {
        #expect(Self.names("/compact x").isEmpty)
        #expect(Self.names("/compact ").isEmpty)
        #expect(Self.names("/co\n").isEmpty)
    }

    @Test func textWithoutALeadingSlashListsNothing() {
        #expect(Self.names("co").isEmpty)
        #expect(Self.names("").isEmpty)
        #expect(Self.names("hi /co").isEmpty)
    }

    @Test func unavailableCommandsAreNeverListed() {
        #expect(Self.names("/he").isEmpty)
        #expect(Self.names("/help").isEmpty)
    }

    @Test func aliasesMatch() {
        let commands = [Self.command("config", aliases: ["settings"]), Self.command("usage", aliases: ["cost"])]
        #expect(Self.names("/set", in: commands) == ["config"])
        #expect(Self.names("/ost", in: commands) == ["usage"])
    }

    @Test func matchingIgnoresCase() {
        #expect(Self.names("/CO").prefix(3) == ["compact", "context", "config"])
    }

    @Test func atMostEight() {
        let commands = (1...12).map { Self.command("a\($0)") }
        #expect(Self.names("/a", in: commands) == (1...8).map { "a\($0)" })
    }
}
