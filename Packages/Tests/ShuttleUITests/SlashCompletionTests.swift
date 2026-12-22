import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct SlashCompletionTests {
    private static func command(_ name: String, aliases: [String] = [], available: Bool = true,
                                group: ShuttleCore.CommandGroup? = nil) -> SlashCommand {
        SlashCommand(name: name, summary: name, argumentHint: nil, aliases: aliases, isAvailable: available,
                     group: group)
    }

    private static let bundled = ReportedClaudeCatalog.catalog.commands

    private static func names(_ text: String, in commands: [SlashCommand] = bundled) -> [String] {
        SlashToken.at(NSRange(location: text.utf16.count, length: 0), in: text)
            .map { SlashCompletion.matches(for: $0, in: commands).map(\.name) } ?? []
    }

    @Test func slashListsAvailableCommands() {
        let commands = [Self.command("compact"), Self.command("help", available: false), Self.command("usage")]
        #expect(Self.names("/", in: commands) == ["compact", "usage"])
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

    @Test func noLimit() {
        let commands = (1...120).map { Self.command("a\($0)") }
        #expect(Self.names("/a", in: commands).count == 120)
        #expect(Self.names("/") == Self.bundled.filter(\.isAvailable).map(\.name))
    }

    // MARK: - Sections

    private static let mixed = [
        command("recount", group: .command), command("tidy", group: .skill), command("team:code", group: .plugin),
        command("commit", group: .skill), command("compact", group: .command), command("mine"),
    ]

    @Test func sectionsInOrder() {
        let sections = SlashSections.sections(of: Self.mixed)
        #expect(sections.map(\.title) == ["Commands", "Plugins", "Skills"])
        #expect(sections.map { $0.commands.map(\.name) }
                == [["recount", "compact", "mine"], ["team:code"], ["tidy", "commit"]])
        #expect(SlashSections.sections(of: [Self.command("x", group: .skill)]).map(\.title) == ["Skills"])
        #expect(SlashSections.sections(of: []).isEmpty)
    }

    @Test func nilGroupIsACommand() {
        #expect(SlashSections.sections(of: [Self.command("mine")]).map(\.title) == ["Commands"])
    }

    @Test func prefixMatchesLeadTheirSection() {
        #expect(Self.names("/co", in: Self.mixed) == ["compact", "recount", "team:code", "commit"])
    }

    @Test func firstChoiceIsThePrefixMatch() throws {
        func token(_ marked: String) throws -> SlashToken { try #require(MarkedText(marked).token) }
        let commands = [Self.command("recount", group: .command), Self.command("commit", group: .skill)]
        let matches = SlashCompletion.matches(for: try token("/co|"), in: commands)
        #expect(matches.map(\.name) == ["recount", "commit"])
        for (marked, choice) in [("/co|", 1), ("/oun|", 0), ("/|", 0)] {
            let token = try token(marked)
            #expect(SlashCompletion.firstChoice(matches, for: token) == choice)
        }
    }

    // MARK: - Anywhere in the text

    @Test func theStartListsEverything() {
        #expect(Self.names("/", in: Self.mixed)
                == ["recount", "compact", "mine", "team:code", "tidy", "commit"])
    }

    @Test func laterOnlySkillsAndPlugins() {
        #expect(Self.names("fix this /", in: Self.mixed) == ["team:code", "tidy", "commit"])
        #expect(Self.names("fix\n/co", in: Self.mixed) == ["team:code", "commit"])
        #expect(Self.names("fix /compact", in: Self.mixed).isEmpty)
    }

    @Test func aPathOrAddressNeverOpensTheList() {
        let commands = Self.mixed + ["claude-api", "transitions-dev", "update-config", "team:apis"]
            .map { Self.command($0, group: .skill) }
        let draft = ComposerDraft()
        func typed(_ text: String) -> [[String]] {
            draft.text = "look at "
            return text.map { character in
                let text = draft.text + String(character)
                draft.typed(text, selection: NSRange(location: text.utf16.count, length: 0))
                return draft.openToken.map { SlashCompletion.matches(for: $0, in: commands).map(\.name) } ?? []
            }
        }
        #expect(typed("https://a.com/b").allSatisfy { $0.isEmpty })
        #expect(typed("a/b/c").allSatisfy { $0.isEmpty })
        #expect(typed("/Users/chris").dropFirst(2).allSatisfy { $0.isEmpty })
        #expect(typed("/dev").last == [])
        #expect(typed("/config").last == [])
        #expect(typed("/api").last == ["team:apis"])
    }

    @Test func laterInTheTextOnlyTheStartOfANameMatches() {
        let commands = [Self.command("claude-api", group: .skill), Self.command("tools:api-check", group: .plugin),
                        Self.command("api", group: .skill)]
        #expect(Self.names("check /api", in: commands) == ["tools:api-check", "api"])
        #expect(Self.names("check /tools:a", in: commands) == ["tools:api-check"])
        #expect(Self.names("check /check", in: commands).isEmpty)
        #expect(Self.names("/api", in: commands) == ["tools:api-check", "api", "claude-api"])
    }

    @Test func aFinishedNameIsTheFirstChoice() throws {
        let commands = [Self.command("review-helper", group: .skill), Self.command("review", group: .skill)]
        let token = try #require(MarkedText("fix /review|").token)
        #expect(SlashCompletion.firstChoice(SlashCompletion.matches(for: token, in: commands), for: token) == 1)
    }

    // MARK: - List

    @Test(arguments: [(0, 680, 0, 420), (120, 680, 120, 420), (400, 680, 260, 420), (50, 380, 0, 380)])
    func theListLinesUpWithTheSlashInsideTheBox(slash: CGFloat, box: CGFloat, leading: CGFloat, width: CGFloat) {
        let frame = SlashListLayout.frame(slash: slash, boxWidth: box)
        #expect(frame.leading == leading)
        #expect(frame.width == width)
    }

    private static let many = (1...100).map { number in
        command("c\(number)", group: number <= 40 ? .command : number <= 70 ? .plugin : .skill)
    }

    @Test func headersShowOnlyWithSeveralSections() {
        #expect(SlashListRow.rows(of: Self.many).compactMap(\.header) == ["Commands", "Plugins", "Skills"])
        #expect(SlashListRow.rows(of: Array(Self.many.prefix(40))).allSatisfy { $0.header == nil })
        #expect(SlashListRow.rows(of: Self.many).map(\.command) == Self.many)
    }

    @MainActor private final class Hosted {
        let host: NSHostingView<AnyView>
        let window: NSWindow

        init(_ view: AnyView) {
            host = NSHostingView(rootView: view)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
        }

        /// Lays out now, since the window's own pass has no set time; the pause lets a late scroll show itself.
        func settle() async {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
        }
    }

    private static func list(_ selection: Int) -> AnyView {
        AnyView(SlashCompletionList(commands: many, selection: selection) { _ in }
            .fixedSize(horizontal: false, vertical: true))
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    @Test func aLongListStaysWithinItsHeight() {
        let host = NSHostingView(rootView: Self.list(0))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height <= 320)
        #expect(host.fittingSize.height > 300)
    }

    @Test func theSelectedRowIsScrolledIntoViewOnlyWhenNeeded() async throws {
        let hosted = Hosted(Self.list(0))
        defer { hosted.window.close() }
        func visible() -> ClosedRange<CGFloat> {
            let rect = scroll.documentVisibleRect
            return rect.minY...rect.maxY
        }
        await hosted.settle()
        let scroll = try #require(Self.scrollView(in: hosted.host))
        let rows = SlashListRow.rows(of: Self.many)
        func frame(_ index: Int) -> (top: CGFloat, bottom: CGFloat) {
            let top = rows[..<index].map(\.height).reduce(0, +)
            return (top, top + rows[index].height)
        }
        let top = visible().lowerBound
        #expect(top <= 0)
        hosted.host.rootView = Self.list(2)
        await hosted.settle()
        #expect(visible().lowerBound == top)
        for index in [7, 8, 39, 40, 41, 71, 99, 98, 50, 1, 0, 99, 0] {
            hosted.host.rootView = Self.list(index)
            await hosted.settle()
            let row = frame(index)
            #expect(visible().lowerBound <= row.top + 1, "\(index)")
            #expect(visible().upperBound >= row.bottom - 1, "\(index)")
        }
    }

    @Test func aSelectionInALaterSectionShowsAtOnce() async throws {
        let hosted = Hosted(Self.list(80))
        defer { hosted.window.close() }
        hosted.host.layoutSubtreeIfNeeded()
        let scroll = try #require(Self.scrollView(in: hosted.host))
        #expect(scroll.documentVisibleRect.minY > 2_000)
    }

    @Test func anUnchangedRowPicksForTheLatestOwner() async {
        var picked: [String] = []
        func list(_ owner: String) -> AnyView {
            AnyView(SlashCompletionList(commands: Self.many, selection: 0) { picked.append("\(owner) \($0.name)") }
                .fixedSize(horizontal: false, vertical: true).frame(maxHeight: .infinity, alignment: .top))
        }
        let hosted = Hosted(list("a"))
        defer { hosted.window.close() }
        await hosted.settle()
        hosted.host.rootView = list("b")
        await hosted.settle()
        await hosted.window.click(at: NSPoint(x: 80, y: 500 - 6 - 24 - 14))
        #expect(picked == ["b c1"])
    }
}
