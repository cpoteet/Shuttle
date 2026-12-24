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
        #expect(sections.map(\.title) == ["Commands", "Skills", "Plugins"])
        #expect(sections.map { $0.commands.map(\.name) }
                == [["recount", "compact", "mine"], ["tidy", "commit"], ["team:code"]])
        #expect(SlashSections.sections(of: [Self.command("x", group: .skill)]).map(\.title) == ["Skills"])
        #expect(SlashSections.sections(of: []).isEmpty)
    }

    @Test func nilGroupIsACommand() {
        #expect(SlashSections.sections(of: [Self.command("mine")]).map(\.title) == ["Commands"])
    }

    @Test func prefixMatchesLeadTheirSection() {
        #expect(Self.names("/co", in: Self.mixed) == ["compact", "recount", "commit", "team:code"])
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

    // MARK: - Tabs

    @Test func tabsCountEachKindInTheOrderOfTheSections() {
        let tabs = SlashTabs(Self.mixed)
        #expect(tabs.items.map(\.title) == ["All", "Commands", "Skills", "Plugins"])
        #expect(tabs.items.map(\.count) == [nil, 3, 2, 1])
        #expect(tabs.selected == .all)
        #expect(tabs.shown.map(\.name) == ["recount", "compact", "mine", "tidy", "commit", "team:code"])
    }

    @Test func aTabShowsItsKindAlone() {
        let tabs = SlashTabs(Self.mixed, selected: .group(.skill))
        #expect(tabs.selected == .group(.skill))
        #expect(tabs.shown.map(\.name) == ["tidy", "commit"])
        #expect(tabs.items == SlashTabs(Self.mixed).items)
    }

    @Test func aTabWithNothingLeftIsGoneAndAllShows() {
        let tabs = SlashTabs(Self.mixed.filter { $0.group != .plugin }, selected: .group(.plugin))
        #expect(tabs.items.map(\.title) == ["All", "Commands", "Skills"])
        #expect(tabs.selected == .all)
        #expect(tabs.shown.count == 5)
    }

    @Test func oneKindHasNoTabs() {
        #expect(SlashTabs([Self.command("a"), Self.command("b")]).items.isEmpty)
        #expect(SlashTabs([]).items.isEmpty)
    }

    @Test func tabsLeaveOutWhatIsUnavailable() {
        let tabs = SlashTabs(Self.mixed + [Self.command("help", available: false, group: .command)])
        #expect(tabs.items.map(\.count) == [nil, 3, 2, 1])
        #expect(!tabs.shown.contains { $0.name == "help" })
    }

    // MARK: - Pinned heading

    @Test func theHeadingOfTheSectionOnTopStaysUntilTheNextPushesItOut() {
        let rows = SlashListRow.rows(of: Self.many)
        let headings = PinnedHeading.all(in: rows)
        let section = rows[..<40].map(\.height).reduce(0, +)
        #expect(headings.map(\.title) == ["Commands", "Skills", "Plugins"])
        #expect(headings.prefix(2).map(\.top) == [0, section])
        #expect(headings[0].room == section - SlashListRow.headerHeight)
        #expect(PinnedHeading.shift(at: 0, room: 500) == 0)
        #expect(PinnedHeading.shift(at: -6, room: 500) == 0)
        #expect(PinnedHeading.shift(at: -106, room: 500) == 100)
        #expect(PinnedHeading.shift(at: -510, room: 500) == 500)
        #expect(PinnedHeading.all(in: SlashListRow.rows(of: Array(Self.many.prefix(40)))).isEmpty)
    }

    // MARK: - Anywhere in the text

    @Test func theStartListsEverything() {
        #expect(Self.names("/", in: Self.mixed)
                == ["recount", "compact", "mine", "tidy", "commit", "team:code"])
    }

    @Test func laterOnlySkillsAndPlugins() {
        #expect(Self.names("fix this /", in: Self.mixed) == ["tidy", "commit", "team:code"])
        #expect(Self.names("fix\n/co", in: Self.mixed) == ["commit", "team:code"])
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
        #expect(Self.names("check /api", in: commands) == ["api", "tools:api-check"])
        #expect(Self.names("check /tools:a", in: commands) == ["tools:api-check"])
        #expect(Self.names("check /check", in: commands).isEmpty)
        #expect(Self.names("/api", in: commands) == ["api", "claude-api", "tools:api-check"])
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
        command("c\(number)", group: number <= 40 ? .command : number <= 70 ? .skill : .plugin)
    }

    @Test func headersShowOnlyWithSeveralSections() {
        #expect(SlashListRow.rows(of: Self.many).compactMap(\.header) == ["Commands", "Skills", "Plugins"])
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
        AnyView(SlashCompletionList(tabs: SlashTabs(many), selection: selection) { _ in }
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
            if rows[index].header == nil {
                #expect(visible().lowerBound + SlashListRow.headerHeight <= row.top + 1, "under the heading: \(index)")
            }
            #expect(visible().upperBound >= row.bottom - 1, "\(index)")
        }
    }

    @Test(arguments: [SlashTabStrip.height + 12, 200])
    func theWheelScrollsOnTheHeadingToo(fromTop: CGFloat) async throws {
        let hosted = Hosted(AnyView(Self.list(20).frame(maxHeight: .infinity, alignment: .top)))
        defer { hosted.window.close() }
        await hosted.settle()
        let scroll = try #require(Self.scrollView(in: hosted.host))
        let start = scroll.documentVisibleRect.minY
        #expect(start > 100)
        // An event made this way has no window, so its place on the screen counts; this window starts at 0, 0.
        hosted.window.setFrameOrigin(.zero)
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 60,
                                         wheel2: 0, wheel3: 0))
        let screen = try #require(NSScreen.screens.first).frame.height
        wheel.location = CGPoint(x: 100, y: screen - 500 + fromTop)
        let event = try #require(NSEvent(cgEvent: wheel))
        #expect(event.locationInWindow == NSPoint(x: 100, y: 500 - fromTop))
        let target = try #require(hosted.host.hitTest(event.locationInWindow))
        for _ in 0..<30 where scroll.documentVisibleRect.minY >= start {
            target.scrollWheel(with: event)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(scroll.documentVisibleRect.minY < start)
    }

    @Test func noRowShowsAboveOrBehindThePinnedHeading() async throws {
        var picked: [String] = []
        let hosted = Hosted(AnyView(SlashCompletionList(tabs: SlashTabs(Self.many), selection: 20) {
            picked.append($0.name)
        }.fixedSize(horizontal: false, vertical: true).frame(maxHeight: .infinity, alignment: .top)))
        defer { hosted.window.close() }
        await hosted.settle()
        for y in [2, SlashListRow.headerHeight - 2] {
            await hosted.window.click(at: NSPoint(x: 80, y: 500 - SlashTabStrip.height - y))
        }
        #expect(picked.isEmpty)
        await hosted.window.click(at: NSPoint(x: 80, y: 500 - SlashTabStrip.height - SlashListRow.headerHeight - 8))
        #expect(picked.count == 1)
    }

    @Test func aSelectionInALaterSectionShowsAtOnce() async throws {
        let hosted = Hosted(Self.list(80))
        defer { hosted.window.close() }
        hosted.host.layoutSubtreeIfNeeded()
        let scroll = try #require(Self.scrollView(in: hosted.host))
        #expect(scroll.documentVisibleRect.minY > 2_000)
    }

    @Test func everyTabKeepsTheCardsHeight() {
        func height(_ tab: SlashTab) -> CGFloat {
            let few = [Self.command("a", group: .command), Self.command("b", group: .command),
                       Self.command("c", group: .skill)]
            let host = NSHostingView(rootView: SlashCompletionList(tabs: SlashTabs(few, selected: tab), selection: 0)
                { _ in }.fixedSize(horizontal: false, vertical: true))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        #expect(height(.group(.skill)) == height(.all))
        #expect(height(.group(.command)) == height(.all))
    }

    @Test func aTabStartsAtItsTop() async throws {
        func list(_ tab: SlashTab, _ selection: Int) -> AnyView {
            AnyView(SlashCompletionList(tabs: SlashTabs(Self.many, selected: tab), selection: selection) { _ in }
                .fixedSize(horizontal: false, vertical: true))
        }
        let hosted = Hosted(list(.all, 80))
        defer { hosted.window.close() }
        await hosted.settle()
        hosted.host.rootView = list(.group(.skill), 0)
        await hosted.settle()
        #expect(try #require(Self.scrollView(in: hosted.host)).documentVisibleRect.minY <= 0)
    }

    @Test func anUnchangedRowPicksForTheLatestOwner() async {
        var picked: [String] = []
        func list(_ owner: String) -> AnyView {
            AnyView(SlashCompletionList(tabs: SlashTabs(Self.many), selection: 0) {
                picked.append("\(owner) \($0.name)")
            }
                .fixedSize(horizontal: false, vertical: true).frame(maxHeight: .infinity, alignment: .top))
        }
        let hosted = Hosted(list("a"))
        defer { hosted.window.close() }
        await hosted.settle()
        hosted.host.rootView = list("b")
        await hosted.settle()
        await hosted.window.click(at: NSPoint(x: 80, y: 500 - SlashTabStrip.height - 6 - 24 - 14))
        #expect(picked == ["b c1"])
    }
}
