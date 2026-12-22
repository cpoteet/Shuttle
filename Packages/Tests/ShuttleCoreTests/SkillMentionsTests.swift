import Foundation
import Testing
@testable import ShuttleCore

struct SkillMentionsTests {
    private static let names: Set = ["probe", "probe-word", "tools:lint"]

    private static func found(_ text: String, marker: Character = "/") -> [String] {
        SkillMentions.find(in: text, names: names, marker: marker).map(\.name)
    }

    @Test(arguments: [
        ("/probe", ["probe"]),
        ("please /probe-word this, then /tools:lint.", ["probe-word", "tools:lint"]),
        ("line\n/probe", ["probe"]),
        ("/probe and /probe", ["probe", "probe"]),
        ("really, /probe?!", ["probe"]),
        ("(see /probe)", ["probe"]),
        ("/probe—then this", []),
        ("/probe— then this", ["probe"]),
        ("/probe–", ["probe"]),
        ("*see /probe*", ["probe"]),
    ])
    func namesAreFoundAnywhere(text: String, expected: [String]) {
        #expect(Self.found(text) == expected)
    }

    @Test(arguments: ["/probe/x", "/probe/", "a/probe", "https://x.com/probe", "/probes", "/probe-x", "/probe.md",
                      "/tools", "(/probe)", "/Probe", "/ probe", "/", "probe", ""])
    func otherTextIsNoMention(text: String) {
        #expect(Self.found(text).isEmpty)
    }

    @Test func theRangeHoldsTheMarkerAndTheNameOnly() {
        let text = "é please /probe-word, then\n/tools:lint."
        let mentions = SkillMentions.find(in: text, names: Self.names)
        #expect(mentions.map { String(text[$0.range]) } == ["/probe-word", "/tools:lint"])
    }

    @Test func anotherMarkerFindsOnlyItsOwn() {
        #expect(Self.found("$probe but not /probe-word or $HOME", marker: "$") == ["probe"])
    }

    @Test func onlyAvailableSkillsAndPluginCommandsAreMentionable() {
        func command(_ name: String, _ group: CommandGroup?, isAvailable: Bool = true) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: nil, aliases: [], isAvailable: isAvailable,
                         group: group)
        }
        let catalog = EngineCatalog(current: [], more: [], commands: [
            command("compact", .command), command("unknown", nil), command("probe", .skill),
            command("tools:lint", .plugin), command("off", .skill, isAvailable: false),
        ])
        #expect(catalog.mentionableNames == ["probe", "tools:lint"])
    }
}
