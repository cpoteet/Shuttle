import Foundation
import ShuttleCore
import Testing
import UniformTypeIdentifiers
@testable import ShuttleUI

@MainActor
final class FakeFolderActions: FolderActions {
    enum Call: Equatable {
        case reveal(URL)
        case copyPath(URL)
        case openInTerminal(URL)
        case chooseFolder(String)
        case chooseFiles
    }

    var calls: [Call] = []
    var chosenFolder: URL?
    var chosenFiles: [URL] = []

    func reveal(_ url: URL) { calls.append(.reveal(url)) }
    func copyPath(_ url: URL) { calls.append(.copyPath(url)) }
    func openInTerminal(_ url: URL) { calls.append(.openInTerminal(url)) }

    func chooseFolder(prompt: String) async -> URL? {
        calls.append(.chooseFolder(prompt))
        return chosenFolder
    }

    func chooseFiles() async -> [URL] {
        calls.append(.chooseFiles)
        return chosenFiles
    }
}

@MainActor
struct FolderActionsTests {
    private static let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    private static let folder = URL(fileURLWithPath: "/Users/someone/Documents/Claude/Clarc", isDirectory: true)

    @Test func terminalIsTheAppThatOpensCommandFiles() {
        var asked: [String] = []
        let iTerm = URL(fileURLWithPath: "/Applications/iTerm.app", isDirectory: true)
        let url = TerminalApp.url { type in
            asked.append(type.identifier)
            return iTerm
        }
        #expect(url == iTerm)
        #expect(asked == ["com.apple.terminal.shell-script"])
    }

    @Test func terminalFallsBackToTerminalApp() {
        let url = TerminalApp.url { _ in nil }
        #expect(url.path(percentEncoded: false).hasSuffix("/System/Applications/Utilities/Terminal.app")
                || url.path(percentEncoded: false).hasSuffix("/System/Applications/Utilities/Terminal.app/"))
        #expect(url == TerminalApp.fallback)
    }

    @Test func pathShowsHomeAsTilde() {
        #expect(FolderMenuItems.displayPath(Self.folder, home: Self.home) == "~/Documents/Claude/Clarc")
        #expect(FolderMenuItems.displayPath(Self.home, home: Self.home) == "~")
        let sibling = URL(fileURLWithPath: "/Users/someoneelse/code", isDirectory: true)
        #expect(FolderMenuItems.displayPath(sibling, home: Self.home) == "/Users/someoneelse/code")
        let outside = URL(fileURLWithPath: "/opt/work", isDirectory: true)
        #expect(FolderMenuItems.displayPath(outside, home: Self.home) == "/opt/work")
    }

    @Test func copiedPathIsAbsoluteWithoutTrailingSlash() {
        #expect(FolderMenuItems.absolutePath(Self.folder) == "/Users/someone/Documents/Claude/Clarc")
        #expect(FolderMenuItems.absolutePath(URL(fileURLWithPath: "/tmp/../opt/a b/", isDirectory: true))
                == "/opt/a b")
        #expect(FolderMenuItems.absolutePath(URL(fileURLWithPath: "/", isDirectory: true)) == "/")
    }

    private static func items(_ place: FolderMenuItems.Place = .folder, isUnsent: Bool = true, extra: [URL] = [],
                              recent: [URL] = []) -> FolderMenuItems {
        FolderMenuItems(folder: folder, place: place, extraFolders: extra, recentFolders: recent, isUnsent: isUnsent,
                        home: home)
    }

    @Test func recentLeavesOutTheCurrentFolderAndKeepsFive() {
        let recent = [Self.folder] + (1...7).map { URL(fileURLWithPath: "/work/p\($0)", isDirectory: true) }
        let same = URL(fileURLWithPath: "/Users/someone/Documents/Claude/Clarc/", isDirectory: false)
        let items = FolderMenuItems(folder: same, place: .folder, extraFolders: [], recentFolders: recent,
                                    isUnsent: true, home: Self.home)
        #expect(items.recent.map(\.lastPathComponent) == ["p1", "p2", "p3", "p4", "p5"])
    }

    @Test func aWorktreeIsNamedWithItsProject() {
        let items = FolderMenuItems(folder: Self.folder, label: "Shuttle · fix-login", place: .folder, extraFolders: [],
                                    recentFolders: [], isUnsent: false, home: Self.home)
        #expect(items.name == "Shuttle · fix-login")
        #expect(items.path == "~/Documents/Claude/Clarc")
        #expect(FolderMenuItems(folder: Self.folder, label: "Shuttle · fix-login", place: .noFolder, extraFolders: [],
                                recentFolders: [], isUnsent: false).name == "No folder")
    }

    @Test func aRecentFolderHasTheNameItWasGiven() {
        let items = FolderMenuItems(folder: Self.folder, place: .unchosen, extraFolders: [],
                                    recentFolders: [Self.other, Self.home], isUnsent: true, home: Self.home,
                                    chosenName: { $0 == Self.other ? "My app" : nil })
        #expect(items.rows.suffix(2) == [.choice("My app", .recent(Self.other)),
                                         .choice("someone", .recent(Self.home))])
    }

    @Test func onlyFoldersInTheSidebarHaveAColor() {
        let own = URL(fileURLWithPath: "/work/own", isDirectory: true)
        let items = FolderMenuItems(folder: Self.folder, place: .folder, extraFolders: [],
                                    recentFolders: [own, Self.other], isUnsent: true, home: Self.home) {
            [Self.folder: .red, own: .teal][$0]
        }
        #expect(items.thread == .red)
        #expect(items.recentThreads == [own: .teal])
    }

    // MARK: - Rows

    private static let other = URL(fileURLWithPath: "/work/other", isDirectory: true)
    private static let folderRows: [FolderMenuItems.Row] = [
        .choice("Show in Finder", .reveal), .choice("Copy path", .copyPath),
        .choice("Open in Terminal", .openInTerminal), .divider,
        .choice("Change folder…", .changeFolder), .choice("Add another folder…", .addFolder),
    ]
    private static let recentRows: [FolderMenuItems.Row] = [
        .divider, .header("Recent"), .choice("other", .recent(other)),
    ]

    @Test func anUnsentSessionInAFolderCanMoveToNoFolderOrARecentOne() {
        #expect(Self.items(recent: [Self.other]).rows
                == Self.folderRows + [.choice("No folder", .noFolder)] + Self.recentRows)
        #expect(Self.items().rows == Self.folderRows + [.choice("No folder", .noFolder)])
    }

    @Test func aStartedSessionInAFolderHasNeither() {
        #expect(Self.items(isUnsent: false, recent: [Self.other]).rows == Self.folderRows)
    }

    @Test func anUnsentSessionWithoutAFolderCanTakeOne() {
        #expect(Self.items(.noFolder, recent: [Self.other]).rows
                == [.choice("Choose folder…", .chooseFolder)] + Self.recentRows)
        #expect(Self.items(.noFolder).rows == [.choice("Choose folder…", .chooseFolder)])
    }

    @Test func aSessionThatNeedsAFolderCanAlsoGoWithout() {
        let items = Self.items(.unchosen, recent: [Self.other])
        #expect(items.rows
                == [.choice("Choose folder…", .chooseFolder), .choice("No folder", .noFolder)] + Self.recentRows)
        #expect(items.name == "Choose folder")
        #expect(!items.help.contains("/"))
    }

    @Test func aStartedSessionWithoutAFolderInsertsAPathOrChanges() {
        #expect(Self.items(.noFolder, isUnsent: false, recent: [Self.other]).rows
                == [.choice("Insert folder path…", .insertPath), .choice("Change folder…", .changeFolder)])
    }

    @Test func withoutAFolderTheChipNamesNone() {
        #expect(Self.items().name == "Clarc")
        #expect(Self.items(.noFolder).name == "No folder")
        #expect(!Self.items(.noFolder).help.contains("/"))
        #expect(Self.items().help == "~/Documents/Claude/Clarc")
    }

    @Test func extraFoldersCarryTheirPathAndURL() {
        let urls = ["/Users/someone/dotfiles", "/opt/work"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let items = Self.items(extra: urls)
        #expect(items.path == "~/Documents/Claude/Clarc")
        #expect(items.extraFolders == [ExtraFolder(url: urls[0], path: "~/dotfiles"),
                                       ExtraFolder(url: urls[1], path: "/opt/work")])
    }

    // MARK: - Actions

    @MainActor private final class Log {
        let actions = FakeFolderActions()
        var changed: [URL] = []
        var added: [URL] = []
        var leftFolder = 0

        func perform(_ action: FolderMenuItems.Action, on items: FolderMenuItems? = nil) async {
            await (items ?? FolderActionsTests.items()).perform(
                action, with: actions, onChangeFolder: { changed.append($0) }, onAddFolder: { added.append($0) },
                onNoFolder: { leftFolder += 1 })
        }
    }

    @Test func actionsGoToTheFolderActions() async {
        let log = Log()
        for action: FolderMenuItems.Action in [.reveal, .copyPath, .openInTerminal] { await log.perform(action) }
        #expect(log.actions.calls == [.reveal(Self.folder), .copyPath(Self.folder), .openInTerminal(Self.folder)])
        #expect(log.changed.isEmpty && log.added.isEmpty && log.leftFolder == 0)
    }

    @Test func chosenFoldersChangeOrAdd() async {
        let log = Log()
        let picked = URL(fileURLWithPath: "/work/picked", isDirectory: true)
        await log.perform(.changeFolder)
        #expect(log.changed.isEmpty)

        log.actions.chosenFolder = picked
        await log.perform(.changeFolder)
        await log.perform(.addFolder)
        await log.perform(.recent(Self.other))
        #expect(log.changed == [picked, Self.other])
        #expect(log.added == [picked])
        #expect(log.actions.calls == [.chooseFolder("Change Folder"), .chooseFolder("Change Folder"),
                                      .chooseFolder("Add Folder")])
        await log.perform(.noFolder)
        #expect(log.leftFolder == 1)
        #expect(log.changed.count == 2 && log.added.count == 1)
    }

    @Test func withoutAFolderAChosenOneIsTakenOrItsPathInserted() async {
        let log = Log()
        let picked = URL(fileURLWithPath: "/work/picked", isDirectory: true)
        await log.perform(.chooseFolder, on: Self.items(.noFolder))
        await log.perform(.insertPath, on: Self.items(.noFolder, isUnsent: false))
        #expect(log.changed.isEmpty && log.added.isEmpty)

        log.actions.chosenFolder = picked
        await log.perform(.chooseFolder, on: Self.items(.noFolder))
        #expect(log.changed == [picked] && log.added.isEmpty)
        await log.perform(.insertPath, on: Self.items(.noFolder, isUnsent: false))
        #expect(log.changed == [picked] && log.added == [picked])
        #expect(log.actions.calls == [.chooseFolder("Choose Folder"), .chooseFolder("Insert Path"),
                                      .chooseFolder("Choose Folder"), .chooseFolder("Insert Path")])
    }
}
