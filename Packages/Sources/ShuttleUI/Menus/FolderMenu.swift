import AppKit
import SwiftUI

/// A folder the session reaches beside its own; `path` has the home folder as `~`.
public nonisolated struct ExtraFolder: Sendable, Equatable {
    public let url: URL
    public let path: String
}

public nonisolated struct FolderMenuItems: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case reveal
        case copyPath
        case openInTerminal
        case changeFolder
        case addFolder
        case recent(URL)
    }

    public static let recentLimit = 5

    public let folder: URL
    /// With the home folder as `~`.
    public let path: String
    public let extraFolders: [ExtraFolder]
    public let recent: [URL]

    public init(folder: URL, extraFolders: [URL], recentFolders: [URL], offersRecent: Bool,
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.folder = folder
        path = Self.displayPath(folder, home: home)
        self.extraFolders = extraFolders.map { ExtraFolder(url: $0, path: Self.displayPath($0, home: home)) }
        let current = Self.absolutePath(folder)
        let others = offersRecent ? recentFolders.filter { Self.absolutePath($0) != current } : []
        recent = Array(others.prefix(Self.recentLimit))
    }

    public var name: String { folder.lastPathComponent }

    /// Standardized, with no trailing slash: what "Copy path" puts on the pasteboard.
    public static func absolutePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    public static func displayPath(_ url: URL, home: URL) -> String {
        let path = absolutePath(url)
        let homePath = absolutePath(home)
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// Runs a menu choice; a cancelled folder panel changes nothing.
    @MainActor
    public func perform(_ action: Action, with actions: any FolderActions, onChangeFolder: (URL) -> Void,
                        onAddFolder: (URL) -> Void) async {
        switch action {
        case .reveal: actions.reveal(folder)
        case .copyPath: actions.copyPath(folder)
        case .openInTerminal: actions.openInTerminal(folder)
        case .changeFolder:
            if let chosen = await actions.chooseFolder(prompt: "Change Folder") { onChangeFolder(chosen) }
        case .addFolder:
            if let chosen = await actions.chooseFolder(prompt: "Add Folder") { onAddFolder(chosen) }
        case .recent(let url): onChangeFolder(url)
        }
    }
}

public struct FolderMenu: View {
    @Binding private var menu: ComposerMenu?
    private let items: FolderMenuItems
    private let actions: any FolderActions
    private let onChangeFolder: (URL) -> Void
    private let onAddFolder: (URL) -> Void
    private let onRemoveFolder: (URL) -> Void

    /// `onChangeFolder` gets a chosen or recent folder; the other two get a folder the session reaches as well.
    public init(menu: Binding<ComposerMenu?>, items: FolderMenuItems, actions: any FolderActions,
                onChangeFolder: @escaping (URL) -> Void, onAddFolder: @escaping (URL) -> Void,
                onRemoveFolder: @escaping (URL) -> Void) {
        _menu = menu
        self.items = items
        self.actions = actions
        self.onChangeFolder = onChangeFolder
        self.onAddFolder = onAddFolder
        self.onRemoveFolder = onRemoveFolder
    }

    public var body: some View {
        let isOpen = menu == .folder
        Button { menu = isOpen ? nil : .folder } label: {
            ComposerChipLabel(items.name, systemImage: "folder", tone: .secondary)
        }
        .buttonStyle(ComposerChipButtonStyle(isOpen: isOpen))
        .help(items.path)
        .accessibilityLabel("Folder")
        .accessibilityValue(items.name)
        .background {
            Button("Copy Path") { run(.copyPath) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .composerMenu(isPresented: isOpen, edge: .leading, onDismiss: { menu = nil }) {
            FolderMenuContent(items: items, onAction: run) { folder in
                menu = nil
                onRemoveFolder(folder)
            }
        }
    }

    private func run(_ action: FolderMenuItems.Action) {
        menu = nil
        Task { await items.perform(action, with: actions, onChangeFolder: onChangeFolder, onAddFolder: onAddFolder) }
    }
}

struct FolderMenuContent: View {
    let items: FolderMenuItems
    let onAction: (FolderMenuItems.Action) -> Void
    let onRemoveFolder: (URL) -> Void

    var body: some View {
        ComposerMenuCard(width: 260) {
            VStack(alignment: .leading, spacing: 0) {
                FolderPathText(path: items.path)
                    .frame(height: ExtraFolderRow.height)
                ForEach(items.extraFolders, id: \.url) { folder in
                    ExtraFolderRow(folder: folder) { onRemoveFolder(folder.url) }
                }
            }
            .padding(EdgeInsets(top: 4, leading: 10, bottom: 6, trailing: 6))
            row("Show in Finder", .reveal)
            Button { onAction(.copyPath) } label: {
                HStack(spacing: 10) {
                    Text("Copy path")
                    Spacer(minLength: 8)
                    MenuTrailingText(text: "⌥⌘C")
                }
            }
            .buttonStyle(MenuRowStyle())
            .keyboardShortcut("c", modifiers: [.command, .option])
            row("Open in Terminal", .openInTerminal)
            MenuDivider()
            row("Change folder…", .changeFolder)
            row("Add another folder…", .addFolder)
            if !items.recent.isEmpty {
                MenuDivider()
                MenuSectionHeader(title: "Recent")
                ForEach(items.recent, id: \.self) { folder in
                    Button(folder.lastPathComponent) { onAction(.recent(folder)) }
                        .buttonStyle(MenuRowStyle())
                        .help(FolderMenuItems.absolutePath(folder))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folder")
    }

    private func row(_ title: String, _ action: FolderMenuItems.Action) -> some View {
        Button(title) { onAction(action) }
            .buttonStyle(MenuRowStyle())
    }
}

private struct FolderPathText: View {
    let path: String

    var body: some View {
        Text(path)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(ShuttleTheme.secondaryText)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }
}

struct ExtraFolderRow: View {
    static let height: CGFloat = 20

    let folder: ExtraFolder
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            FolderPathText(path: folder.path)
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: Self.height, height: Self.height)
            }
            .buttonStyle(RemoveButtonStyle())
            .help("Remove \(folder.path)")
            .accessibilityLabel("Remove \(folder.path)")
        }
        .frame(height: Self.height)
    }
}

private struct RemoveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Glyph(configuration: configuration)
    }

    private struct Glyph: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovered || configuration.isPressed ? Color.primary : ShuttleTheme.tertiaryText)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}
