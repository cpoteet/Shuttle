import SwiftUI

/// What a session without messages shows: where it works, so a wrong folder stands out before anything is sent.
public struct SessionStart: View {
    /// How long it is still there after the first message, for the ribbon to run out.
    public static let leavingTime = Duration.seconds(0.7)

    private let place: FolderMenuItems.Place
    private let folder: URL
    private let agentName: String
    private let ribbon: RibbonOnce
    private let isLeaving: Bool
    private let onChangeFolder: () -> Void

    @State private var last = LastPlacement()
    @Environment(\.widthUnderPanel) private var widthUnderPanel
    @Environment(\.startPlacement) private var placement

    public init(place: FolderMenuItems.Place, folder: URL, agentName: String, ribbon: RibbonOnce,
                isLeaving: Bool = false, onChangeFolder: @escaping () -> Void) {
        self.place = place
        self.folder = folder
        self.agentName = agentName
        self.ribbon = ribbon
        self.isLeaving = isLeaving
        self.onChangeFolder = onChangeFolder
    }

    public var body: some View {
        let _ = isLeaving ? () : last.keep(placement)
        let placement = last.placement
        GeometryReader { proxy in
            if proxy.size.width - widthUnderPanel >= Self.minimumWidth {
                VStack(spacing: 0) {
                    art(ribbon.art(for: placement.art))
                    greeting
                        .layoutPriority(1)
                        .opacity(isLeaving ? 0 : 1)
                        .animation(Motion.swap.fade(), value: isLeaving)
                }
                .frame(width: proxy.size.width - widthUnderPanel,
                       height: placement.composerLift > 0 ? placement.greetingHeight : proxy.size.height,
                       alignment: placement.composerLift > 0 ? .bottom : .center)
            }
        }
        .disabled(isLeaving)
        .accessibilityHidden(isLeaving)
        .allowsHitTesting(!isLeaving)
    }

    /// The panel can cover nearly all of a narrow window's thread.
    private static let minimumWidth: CGFloat = 260

    @ViewBuilder
    private func art(_ art: StartPlacement.Art) -> some View {
        switch art {
        case .none: EmptyView()
        case .mark:
            RibbonView(isMark: true, isLeaving: isLeaving)
                .padding(.bottom, 14)
        case .ribbon:
            RibbonView(isLeaving: isLeaving)
                .padding(.bottom, 24)
                .onDisappear { ribbon.shown() }
        }
    }

    private var greeting: some View {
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

/// Where a start that leaves still is, since the message box is on its way down by then.
private final class LastPlacement {
    private(set) var placement = StartPlacement.atTheBottom

    func keep(_ placement: StartPlacement) { self.placement = placement }
}
