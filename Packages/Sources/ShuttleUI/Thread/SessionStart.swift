import SwiftUI

/// What a session without messages shows: where it works, so a wrong folder stands out before anything is sent.
public struct SessionStart: View {
    private let place: FolderMenuItems.Place
    private let folder: URL
    private let agentName: String
    private let onChangeFolder: () -> Void

    @Environment(\.widthUnderPanel) private var widthUnderPanel

    public init(place: FolderMenuItems.Place, folder: URL, agentName: String, onChangeFolder: @escaping () -> Void) {
        self.place = place
        self.folder = folder
        self.agentName = agentName
        self.onChangeFolder = onChangeFolder
    }

    public var body: some View {
        GeometryReader { proxy in
            if proxy.size.width - widthUnderPanel >= Self.minimumWidth {
                content.frame(width: proxy.size.width - widthUnderPanel, height: proxy.size.height)
            }
        }
    }

    /// The panel can cover nearly all of a narrow window's thread.
    private static let minimumWidth: CGFloat = 260

    private var content: some View {
        VStack(spacing: 8) {
            Text(verbatim: Self.title(place, folder: folder))
                .font(.heading(TypeSize.greeting))
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Text(verbatim: Self.detail(place, folder: folder, agentName: agentName))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(place == .noFolder ? "Choose folder" : "Change folder", action: onChangeFolder)
                    .buttonStyle(ActivityLinkButtonStyle())
                    .fixedSize()
            }
            .font(.system(size: TypeSize.body))
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
    }

    nonisolated static func title(_ place: FolderMenuItems.Place, folder: URL) -> String {
        place == .noFolder ? "What do you want to work on?" : "What should we do in \(folder.lastPathComponent)?"
    }

    nonisolated static func detail(_ place: FolderMenuItems.Place, folder: URL, agentName: String,
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        place == .noFolder ? "No folder. \(agentName) asks where before it saves a file."
            : FolderMenuItems.displayPath(folder, home: home)
    }
}
