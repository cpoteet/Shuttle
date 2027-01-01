import ShuttleCore
import SwiftUI

/// What a session without messages shows: where it works, so a wrong folder stands out before anything is sent.
public struct SessionStart: View {
    /// How long it is still there after the first message, for the ribbon to run out.
    public static let leavingTime = Duration.seconds(0.7)

    private let place: FolderMenuItems.Place
    private let folder: URL
    private let name: String?
    private let agentName: String
    private let problem: String?
    private let ribbon: RibbonOnce
    private let isLeaving: Bool
    private let counts: Bool
    private let onChangeFolder: () -> Void

    private enum Play { case once, asked, drawn }

    @State private var play = Play.once
    @State private var last = LastPlacement()
    @Environment(\.widthUnderPanel) private var widthUnderPanel
    @Environment(\.startPlacement) private var placement
    @Environment(\.isArriving) private var isArriving

    /// Without `counts`, a ribbon that draws to its end plays again in the next new session.
    public init(place: FolderMenuItems.Place, folder: URL, name: String? = nil, agentName: String,
                problem: String? = nil, ribbon: RibbonOnce, isLeaving: Bool = false, counts: Bool = true,
                onChangeFolder: @escaping () -> Void) {
        self.place = place
        self.folder = folder
        self.name = name
        self.agentName = agentName
        self.problem = problem
        self.ribbon = ribbon
        self.isLeaving = isLeaving
        self.counts = counts
        self.onChangeFolder = onChangeFolder
    }

    public var body: some View {
        let _ = isLeaving ? () : last.keep(placement)
        let placement = last.placement
        GeometryReader { proxy in
            if proxy.size.width - widthUnderPanel >= Self.minimumWidth {
                VStack(spacing: 0) {
                    art(placement.art)
                    greeting
                        .layoutPriority(1)
                        .modifier(ArrivalFade(isArriving: isArriving))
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
    private func art(_ room: StartPlacement.Art) -> some View {
        switch room == .ribbon && play != .once ? .ribbon : ribbon.art(for: room) {
        case .none: EmptyView()
        case .mark:
            Group {
                if room == .ribbon {
                    Button { play = .asked } label: { mark.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help("Play the ribbon")
                        .accessibilityLabel("Play the ribbon")
                } else {
                    mark
                }
            }
            .padding(.bottom, 14)
        case .ribbon:
            RibbonView(isDrawn: play == .drawn, delay: isArriving ? Arrival.begin : 0, isLeaving: isLeaving) {
                play = .drawn
                if counts { ribbon.shown() }
            }
            .padding(.bottom, 24)
        }
    }

    private var mark: some View { RibbonView(isMark: true, isLeaving: isLeaving) }

    private var greeting: some View {
        VStack(spacing: 8) {
            Text(verbatim: Self.title(place, folder: folder, name: name))
                .font(.heading(TypeSize.greeting))
                .tracking(-0.6)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Text(verbatim: Self.detail(place, folder: folder, agentName: agentName))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(place == .folder ? "Change folder" : "Choose folder", action: onChangeFolder)
                    .buttonStyle(ActivityLinkButtonStyle())
                    .fixedSize()
            }
            .font(.system(size: TypeSize.body))
            if let problem {
                Text(verbatim: problem)
                    .font(.system(size: TypeSize.body))
                    .foregroundStyle(ShuttleTheme.error)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .help(problem)
                    .frame(maxWidth: 520)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
    }

    /// What the thread's end would say of a session that failed or ended before its first message.
    public static func problem(in model: SessionModel) -> String? {
        model.lastError ?? (model.hasEnded ? "Session ended." : nil)
    }

    nonisolated static func title(_ place: FolderMenuItems.Place, folder: URL, name: String? = nil) -> String {
        switch place {
        case .folder: "What should we do in \(name ?? folder.lastPathComponent)?"
        case .noFolder: "What do you want to work on?"
        case .unchosen: "Where do you want to work?"
        }
    }

    nonisolated static func detail(_ place: FolderMenuItems.Place, folder: URL, agentName: String,
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        switch place {
        case .folder: FolderMenuItems.displayPath(folder, home: home)
        case .noFolder: "No folder. \(agentName) asks where before it saves a file."
        case .unchosen: "Choose a folder, or start without one."
        }
    }
}

/// Where a start that leaves still is, since the message box is on its way down by then.
private final class LastPlacement {
    private(set) var placement = StartPlacement.atTheBottom

    func keep(_ placement: StartPlacement) { self.placement = placement }
}
