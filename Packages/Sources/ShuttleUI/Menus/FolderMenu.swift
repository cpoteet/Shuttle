import AppKit
import ShuttleCore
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
        case chooseFolder
        case insertPath
        case noFolder
        case recent(URL)
    }

    public enum Place: Sendable, Equatable {
        case folder, noFolder
        /// Nobody has said yet where the session works.
        case unchosen
    }

    public enum Row: Sendable, Equatable {
        case choice(String, Action)
        case divider
        case header(String)
    }

    public static let recentLimit = 5

    public let folder: URL
    /// Where it isn't the folder's own: a worktree's says whose it is.
    private let label: String?
    public let place: Place
    /// With the home folder as `~`.
    public let path: String
    public let extraFolders: [ExtraFolder]
    public let recent: [URL]
    /// The folder's color in the sidebar, and those of the recent ones that have one.
    public let thread: FolderThread?
    public let recentThreads: [URL: FolderThread]
    private let recentNames: [URL: String]
    private let isUnsent: Bool

    public init(folder: URL, label: String? = nil, place: Place, extraFolders: [URL], recentFolders: [URL],
                isUnsent: Bool, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                thread: (URL) -> FolderThread? = { _ in nil }, chosenName: (URL) -> String? = { _ in nil }) {
        self.folder = folder
        self.label = label
        self.place = place
        self.isUnsent = isUnsent
        path = Self.displayPath(folder, home: home)
        self.extraFolders = extraFolders.map { ExtraFolder(url: $0, path: Self.displayPath($0, home: home)) }
        let current = Self.absolutePath(folder)
        let others = isUnsent ? recentFolders.filter { Self.absolutePath($0) != current } : []
        recent = Array(others.prefix(Self.recentLimit))
        self.thread = thread(folder)
        recentThreads = recent.reduce(into: [:]) { $0[$1] = thread($1) }
        recentNames = recent.reduce(into: [:]) { $0[$1] = chosenName($1) }
    }

    public var name: String {
        switch place {
        case .folder: label ?? folder.lastPathComponent
        case .noFolder: "No folder"
        case .unchosen: "Choose folder"
        }
    }

    var help: String {
        switch place {
        case .folder: path
        case .noFolder: "This session has no project folder"
        case .unchosen: "Choose where this session works"
        }
    }

    public var rows: [Row] {
        switch place {
        case .folder:
            [.choice("Show in Finder", .reveal), .choice("Copy path", .copyPath),
             .choice("Open in Terminal", .openInTerminal), .divider,
             .choice("Change folder…", .changeFolder), .choice("Add another folder…", .addFolder)]
                + (isUnsent ? [.choice("No folder", .noFolder)] : []) + recentRows
        case .unchosen:
            [.choice("Choose folder…", .chooseFolder), .choice("No folder", .noFolder)] + recentRows
        case .noFolder where isUnsent:
            [.choice("Choose folder…", .chooseFolder)] + recentRows
        case .noFolder:
            [.choice("Insert folder path…", .insertPath), .choice("Change folder…", .changeFolder)]
        }
    }

    private var recentRows: [Row] {
        recent.isEmpty ? [] : [.divider, .header("Recent")]
            + recent.map { .choice(recentNames[$0] ?? $0.lastPathComponent, .recent($0)) }
    }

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
                        onAddFolder: (URL) -> Void, onNoFolder: () -> Void) async {
        switch action {
        case .reveal: actions.reveal(folder)
        case .copyPath: actions.copyPath(folder)
        case .openInTerminal: actions.openInTerminal(folder)
        case .changeFolder:
            if let chosen = await actions.chooseFolder(prompt: "Change Folder") { onChangeFolder(chosen) }
        case .addFolder:
            if let chosen = await actions.chooseFolder(prompt: "Add Folder") { onAddFolder(chosen) }
        case .chooseFolder:
            if let chosen = await actions.chooseFolder(prompt: "Choose Folder") { onChangeFolder(chosen) }
        case .insertPath:
            if let chosen = await actions.chooseFolder(prompt: "Insert Path") { onAddFolder(chosen) }
        case .noFolder: onNoFolder()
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
    private let onNoFolder: () -> Void

    /// `onAddFolder` gets a folder the session reaches as well, or without a folder the one whose path it inserts.
    public init(menu: Binding<ComposerMenu?>, items: FolderMenuItems, actions: any FolderActions,
                onChangeFolder: @escaping (URL) -> Void, onAddFolder: @escaping (URL) -> Void,
                onRemoveFolder: @escaping (URL) -> Void, onNoFolder: @escaping () -> Void) {
        _menu = menu
        self.items = items
        self.actions = actions
        self.onChangeFolder = onChangeFolder
        self.onAddFolder = onAddFolder
        self.onRemoveFolder = onRemoveFolder
        self.onNoFolder = onNoFolder
    }

    public var body: some View {
        let isOpen = menu == .folder
        Button { menu = isOpen ? nil : .folder } label: {
            ComposerChipLabel(items.name, systemImage: "folder", tone: .secondary)
        }
        .buttonStyle(ComposerChipButtonStyle(isOpen: isOpen))
        .help(items.help)
        .accessibilityLabel("Folder")
        .accessibilityValue(items.name)
        .background {
            if items.place == .folder {
                Button("Copy Path") { run(.copyPath) }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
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
        Task {
            await items.perform(action, with: actions, onChangeFolder: onChangeFolder, onAddFolder: onAddFolder,
                                onNoFolder: onNoFolder)
        }
    }
}

struct FolderMenuContent: View {
    let items: FolderMenuItems
    let onAction: (FolderMenuItems.Action) -> Void
    let onRemoveFolder: (URL) -> Void

    var body: some View {
        ComposerMenuCard(width: 260) {
            if items.place == .folder {
                HStack(alignment: .top, spacing: 8) {
                    if let thread = items.thread {
                        ThreadMark(thread: thread)
                            .padding(.top, 1)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: items.name)
                            .font(.heading(TypeSize.body))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        FolderPathText(path: items.path)
                            .frame(height: ExtraFolderRow.height)
                        ForEach(items.extraFolders, id: \.url) { folder in
                            ExtraFolderRow(folder: folder) { onRemoveFolder(folder.url) }
                        }
                    }
                }
                .padding(EdgeInsets(top: 7, leading: 10, bottom: 4, trailing: 6))
            }
            ForEach(Array(items.rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .choice(let title, let action): choice(title, action)
                case .divider: MenuDivider()
                case .header(let title): MenuSectionHeader(title: title)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folder")
    }

    @ViewBuilder
    private func choice(_ title: String, _ action: FolderMenuItems.Action) -> some View {
        let row = Button { onAction(action) } label: {
            HStack(spacing: 8) {
                if case .recent(let folder) = action, !items.recentThreads.isEmpty { mark(of: folder) }
                Text(verbatim: title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if action == .copyPath {
                    Spacer(minLength: 8)
                    MenuTrailingText(text: "⌥⌘C")
                }
            }
        }
        .buttonStyle(MenuRowStyle())
        switch action {
        case .copyPath: row.keyboardShortcut("c", modifiers: [.command, .option])
        case .recent(let folder): row.help(FolderMenuItems.absolutePath(folder))
        default: row
        }
    }

    /// A folder that isn't in the sidebar has no color, and its name still lines up.
    @ViewBuilder
    private func mark(of folder: URL) -> some View {
        if let thread = items.recentThreads[folder] {
            ThreadMark(thread: thread)
        } else {
            Color.clear.frame(width: SidebarMetrics.icon, height: SidebarMetrics.icon)
        }
    }
}

private struct FolderPathText: View {
    let path: String

    var body: some View {
        Text(path)
            .font(.system(size: TypeSize.small, design: .monospaced))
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
                    .font(.symbol(9, .semibold))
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
                .foregroundStyle(isHovered || configuration.isPressed ? ActivityPalette.text : ShuttleTheme.tertiaryText)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}
