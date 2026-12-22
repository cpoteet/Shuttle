import Foundation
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

    @Test func recentLeavesOutTheCurrentFolderAndKeepsFive() {
        let recent = [Self.folder] + (1...7).map { URL(fileURLWithPath: "/work/p\($0)", isDirectory: true) }
        let same = URL(fileURLWithPath: "/Users/someone/Documents/Claude/Clarc/", isDirectory: false)
        let items = FolderMenuItems(folder: same, extraFolders: [], recentFolders: recent, offersRecent: true,
                                    home: Self.home)
        #expect(items.recent.map(\.lastPathComponent) == ["p1", "p2", "p3", "p4", "p5"])
    }

    @Test func recentFoldersGoAwayWithTheFirstMessage() {
        let other = URL(fileURLWithPath: "/work/other", isDirectory: true)
        let started = FolderMenuItems(folder: Self.folder, extraFolders: [], recentFolders: [other],
                                      offersRecent: false)
        #expect(started.recent == [])
        let unsent = FolderMenuItems(folder: Self.folder, extraFolders: [], recentFolders: [other], offersRecent: true)
        #expect(unsent.recent == [other])
    }

    @Test func extraFoldersAreListedUnderThePath() {
        let extra = URL(fileURLWithPath: "/Users/someone/dotfiles", isDirectory: true)
        let items = FolderMenuItems(folder: Self.folder, extraFolders: [extra], recentFolders: [], offersRecent: true,
                                    home: Self.home)
        #expect(items.name == "Clarc")
        #expect(items.path == "~/Documents/Claude/Clarc")
        #expect(items.extraFolders.map(\.path) == ["~/dotfiles"])
    }

    @Test func extraFoldersCarryTheirURL() {
        let urls = ["/Users/someone/dotfiles", "/opt/work"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let items = FolderMenuItems(folder: Self.folder, extraFolders: urls, recentFolders: [], offersRecent: true,
                                    home: Self.home)
        #expect(items.extraFolders == [ExtraFolder(url: urls[0], path: "~/dotfiles"),
                                       ExtraFolder(url: urls[1], path: "/opt/work")])
    }

    @Test func actionsGoToTheFolderActions() async {
        let fake = FakeFolderActions()
        let items = FolderMenuItems(folder: Self.folder, extraFolders: [], recentFolders: [], offersRecent: true,
                                    home: Self.home)
        var changed: [URL] = []
        var added: [URL] = []
        for action: FolderMenuItems.Action in [.reveal, .copyPath, .openInTerminal] {
            await items.perform(action, with: fake, onChangeFolder: { changed.append($0) },
                                onAddFolder: { added.append($0) })
        }
        #expect(fake.calls == [.reveal(Self.folder), .copyPath(Self.folder), .openInTerminal(Self.folder)])
        #expect(changed.isEmpty && added.isEmpty)
    }

    @Test func chosenFoldersChangeOrAdd() async {
        let fake = FakeFolderActions()
        let items = FolderMenuItems(folder: Self.folder, extraFolders: [], recentFolders: [], offersRecent: true,
                                    home: Self.home)
        var changed: [URL] = []
        var added: [URL] = []
        let picked = URL(fileURLWithPath: "/work/picked", isDirectory: true)

        await items.perform(.changeFolder, with: fake, onChangeFolder: { changed.append($0) },
                            onAddFolder: { added.append($0) })
        #expect(changed.isEmpty)

        fake.chosenFolder = picked
        await items.perform(.changeFolder, with: fake, onChangeFolder: { changed.append($0) },
                            onAddFolder: { added.append($0) })
        await items.perform(.addFolder, with: fake, onChangeFolder: { changed.append($0) },
                            onAddFolder: { added.append($0) })
        let recent = URL(fileURLWithPath: "/work/recent", isDirectory: true)
        await items.perform(.recent(recent), with: fake, onChangeFolder: { changed.append($0) },
                            onAddFolder: { added.append($0) })

        #expect(changed == [picked, recent])
        #expect(added == [picked])
        #expect(fake.calls == [.chooseFolder("Change Folder"), .chooseFolder("Change Folder"),
                               .chooseFolder("Add Folder")])
    }
}
