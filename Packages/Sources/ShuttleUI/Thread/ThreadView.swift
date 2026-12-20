// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MessageListView.swift, Apache License 2.0. Changed: rows from ThreadRows, Shuttle rows, footer and undo flow, no older-message fold, session fade, web preview or empty state.

import ShuttleCore
import SwiftUI

public struct ThreadView: View {
    private let controller: SessionController
    private let density: ThreadDensity

    @State private var scrollPosition = ScrollPosition()
    @State private var isFollowing = true
    @State private var throttle = ScrollThrottle()
    @State private var undo = UndoFlow()
    @State private var shownFile: ShownFile?

    public init(controller: SessionController, density: ThreadDensity) {
        self.controller = controller
        self.density = density
    }

    private var model: SessionModel { controller.model }

    public var body: some View {
        let rows = ThreadRows.build(model: model, density: density)
        let running = RunningTurn(model: model)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(rows) { row in
                    rowView(row, running: running)
                }
                footer(showsWorking: model.isTurnRunning && !rows.contains(where: \.isRunningWork))
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        }
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height,
                          distanceFromBottom: geometry.contentSize.height - geometry.visibleRect.maxY)
        } action: { old, new in
            let decision = ScrollFollow.update(isFollowing, from: old, to: new)
            isFollowing = decision.isFollowing
            if decision.scrollsToBottom { scrollToBottomSoon() }
        }
        .onChange(of: ScrollTrigger(rows: rows, model: model, running: running)) {
            if isFollowing { scrollToBottomSoon() }
        }
        .onChange(of: ObjectIdentifier(controller)) {
            undo = UndoFlow()
            shownFile = nil
            scrollPosition = ScrollPosition(edge: .bottom)
            isFollowing = true
        }
        .sheet(item: $shownFile) { shown in
            FileDiffView(change: shown.change,
                         displayPath: FilePaths.display(shown.change.path, in: controller.request.folder))
        }
        .alert("Undo this reply?", isPresented: undo.isConfirmingBinding, presenting: undo.confirming) { plan in
            Button("Undo", role: .destructive) { undo.confirm(plan, controller: controller) }
            Button("Cancel", role: .cancel) { undo.cancel() }
        } message: { plan in
            Text(verbatim: UndoFlow.confirmation(for: plan, folder: controller.request.folder))
        }
    }

    @ViewBuilder
    private func rowView(_ row: ThreadRow, running: RunningTurn) -> some View {
        switch row {
        case .user(_, let text, let isQueued):
            UserRowView(text: text, isQueued: isQueued)
        case .item(let item):
            itemView(item, isRunning: running.itemIDs.contains(item.id),
                     isStreaming: running.streamingItemID == item.id)
        case .work(_, let summary, let items, let isRunning, let startedAt):
            WorkSummaryView(summary: summary, items: items, isRunning: isRunning,
                            streamingItemID: running.streamingItemID, startedAt: startedAt,
                            folder: controller.request.folder)
        case .changedFiles(let turnID, let files, let ranCommands):
            ChangedFilesCard(files: files, folder: controller.request.folder, agentName: controller.agentName,
                             availability: controller.undoAvailability(turnID: turnID),
                             ranCommands: ranCommands,
                             isUndoing: undo.busyTurnID == turnID, undoLocked: undo.isBusy,
                             error: undo.errors[turnID],
                             onUndo: { undo.start(turnID: turnID, controller: controller) },
                             onOpen: { shownFile = ShownFile(change: $0) })
        case .notice(_, let kind, let text):
            NoticeRowView(kind: kind, text: text)
        }
    }

    @ViewBuilder
    private func itemView(_ item: ThreadItem, isRunning: Bool, isStreaming: Bool) -> some View {
        switch item {
        case .assistant(_, let text):
            MarkdownView(text, isStreaming: isStreaming)
                .textSelection(.enabled)
        case .thinking(_, let text, let durationMs):
            ThinkingRowView(text: text, durationMs: durationMs, isStreaming: isStreaming)
        case .tool(let call, let result):
            ToolRowView(call: call, result: result, isRunning: isRunning)
        case .notice(_, let kind, let text):
            NoticeRowView(kind: kind, text: text)
        case .user(_, let text):
            UserRowView(text: text, isQueued: false)
        }
    }

    @ViewBuilder
    private func footer(showsWorking: Bool) -> some View {
        if showsWorking {
            HStack(spacing: 8) {
                PulseRingView()
                Text("Working…")
                    .font(.system(size: 13))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            .id("footer-working")
        }
        if let error = model.lastError {
            Text(verbatim: error)
                .font(.system(size: 13))
                .foregroundStyle(ShuttleTheme.error)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("footer-error")
        }
        if model.hasEnded {
            Text("Session ended.")
                .font(.system(size: 13))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .id("footer-ended")
        }
    }

    private func scrollToBottomSoon() {
        guard throttle.request() else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            throttle.fired()
            if isFollowing { scrollPosition.scrollTo(edge: .bottom) }
        }
    }
}

// MARK: - Rows

private struct ShownFile: Identifiable {
    let change: FileChange
    var id: String { change.path }
}

struct UserRowView: View {
    let text: String
    let isQueued: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("You")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                if isQueued {
                    Text("Queued")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                }
            }
            Text(verbatim: text)
                .font(.system(size: 15))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The turn that is running now; see docs/notes/implementation-notes.md#turns-in-the-model
struct RunningTurn {
    let itemIDs: Set<String>
    /// The turn's last item while it is text or thinking still being written.
    let streamingItemID: String?
    /// All text and thinking of the turn, in UTF-8 bytes.
    let textLength: Int
    let toolResultCount: Int

    init(model: SessionModel) {
        guard model.isTurnRunning, let turn = model.turns.last, turn.outcome == nil else {
            itemIDs = []
            streamingItemID = nil
            textLength = 0
            toolResultCount = 0
            return
        }
        itemIDs = Set(turn.itemIDs)
        var length = 0
        var results = 0
        var streaming: String?
        for item in model.items where itemIDs.contains(item.id) {
            switch item {
            case .assistant(_, let text), .thinking(_, let text, _):
                length += text.utf8.count
                if item.id == turn.itemIDs.last { streaming = item.id }
            case .tool(_, let result):
                if result != nil { results += 1 }
            case .user, .notice:
                break
            }
        }
        textLength = length
        toolResultCount = results
        streamingItemID = streaming
    }
}

/// Changes whenever the thread may have grown at the bottom, also while text streams above a card.
struct ScrollTrigger: Equatable {
    let count: Int
    let lastID: String?
    let runningTextLength: Int
    let itemCount: Int
    let runningToolResults: Int
    let isTurnRunning: Bool
    let lastError: String?
    let hasEnded: Bool

    init(rows: [ThreadRow], model: SessionModel, running: RunningTurn) {
        count = rows.count
        lastID = rows.last?.id
        runningTextLength = running.textLength
        itemCount = model.items.count
        runningToolResults = running.toolResultCount
        isTurnRunning = model.isTurnRunning
        lastError = model.lastError
        hasEnded = model.hasEnded
    }
}

struct ScrollMetrics: Equatable {
    let contentHeight: CGFloat
    let containerHeight: CGFloat
    let distanceFromBottom: CGFloat
}

// See docs/notes/implementation-notes.md#following-the-thread
nonisolated enum ScrollFollow {
    static let threshold: CGFloat = 120

    struct Decision: Equatable {
        let isFollowing: Bool
        let scrollsToBottom: Bool
    }

    static func update(_ current: Bool, from old: ScrollMetrics, to new: ScrollMetrics) -> Decision {
        guard new.contentHeight == old.contentHeight, new.containerHeight == old.containerHeight else {
            return Decision(isFollowing: current, scrollsToBottom: current)
        }
        return Decision(isFollowing: new.distanceFromBottom < threshold, scrollsToBottom: false)
    }
}

/// At most one pending scroll; a request while one is pending joins it.
struct ScrollThrottle {
    private(set) var isPending = false

    mutating func request() -> Bool {
        guard !isPending else { return false }
        isPending = true
        return true
    }

    mutating func fired() {
        isPending = false
    }
}

extension ThreadRow {
    var isRunningWork: Bool {
        if case .work(_, _, _, true, _) = self { true } else { false }
    }
}

// MARK: - Undo

/// Thread-wide, so a card that scrolls away and back cannot start a second rewind.
@MainActor @Observable
final class UndoFlow {
    private enum Phase: Equatable {
        case idle
        case planning(String)
        case confirming(UndoPlan)
        case undoing(String)
    }

    private var phase = Phase.idle
    private(set) var errors: [String: String] = [:]

    var isBusy: Bool { phase != .idle }

    var busyTurnID: String? {
        switch phase {
        case .idle: nil
        case .planning(let id), .undoing(let id): id
        case .confirming(let plan): plan.turnID
        }
    }

    var confirming: UndoPlan? {
        if case .confirming(let plan) = phase { plan } else { nil }
    }

    var isConfirmingBinding: Binding<Bool> {
        Binding(get: { self.confirming != nil }, set: { shown in
            if !shown, self.confirming != nil { self.phase = .idle }
        })
    }

    func start(turnID: String, controller: SessionController) {
        guard phase == .idle else { return }
        phase = .planning(turnID)
        errors[turnID] = nil
        Task {
            let plan = await controller.planUndo(turnID: turnID)
            if let error = plan.error {
                finish(turnID, error: error)
            } else if plan.mustAsk {
                phase = .confirming(plan)
            } else {
                await run(plan, controller: controller)
            }
        }
    }

    func confirm(_ plan: UndoPlan, controller: SessionController) {
        phase = .undoing(plan.turnID)
        Task { await run(plan, controller: controller) }
    }

    func cancel() {
        if confirming != nil { phase = .idle }
    }

    private func run(_ plan: UndoPlan, controller: SessionController) async {
        phase = .undoing(plan.turnID)
        switch await controller.undo(plan) {
        case .restored:
            finish(plan.turnID, error: nil)
        case .changed(let fresh):
            if let error = fresh.error { finish(plan.turnID, error: error) } else { phase = .confirming(fresh) }
        case .failed:
            finish(plan.turnID, error: controller.model.lastError ?? "These changes couldn't be undone.")
        }
    }

    private func finish(_ turnID: String, error: String?) {
        errors[turnID] = error
        phase = .idle
    }

    nonisolated static func confirmation(for plan: UndoPlan, folder: URL) -> String {
        func names(_ paths: [String]) -> String {
            paths.map { FilePaths.display($0, in: folder) }.joined(separator: ", ")
        }
        let alsoEarlier = "This also restores files the reply before it changed."
        if plan.undoesEarlierReply {
            var text = alsoEarlier
            if !plan.files.isEmpty { text = "Undo restores these files: \(names(plan.files)). \(alsoEarlier)" }
            if !plan.isKnown {
                text += " Shuttle can't tell whether they changed since."
                if !plan.changedSince.isEmpty { text += " Later replies changed: \(names(plan.changedSince))." }
            } else if !plan.changedSince.isEmpty {
                text += " These changed after this reply: \(names(plan.changedSince))."
            }
            return text
        }
        if !plan.isKnown {
            if plan.changedSince.isEmpty {
                return "Shuttle can't tell whether these files changed since. "
                    + "Restore them to how they were before this reply?"
            }
            return "Shuttle can't tell whether this reply's files changed since. "
                + "Later replies also changed: \(names(plan.changedSince)). Undo restores them too."
        }
        if !plan.changedSince.isEmpty {
            return "These files changed after this reply: \(names(plan.changedSince)). Undo restores them too."
        }
        return "Restore these files to how they were before this reply?"
    }
}
