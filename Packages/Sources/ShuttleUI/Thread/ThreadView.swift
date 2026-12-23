// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MessageListView.swift, Apache License 2.0. Changed: rows from ThreadRows, Shuttle rows, footer and undo flow, no older-message fold, session fade, web preview or empty state.

import ShuttleCore
import SwiftUI

public struct ThreadView: View {
    private let controller: SessionController
    private let density: ThreadDensity
    private let skillNames: Set<String>
    private let onShowTask: (String) -> Void
    private let onOpenFile: (FileChange) -> Void

    @State private var scrollPosition = ScrollPosition()
    @State private var follow = ScrollFollow()
    @State private var throttle = ScrollThrottle()
    @State private var rowToggles = RowToggleRelay()
    @State private var stackChoice = ThreadStackChoice()
    @State private var undo = UndoFlow()
    @State private var shownImage: ShownImage?
    @State private var viewport = CGSize(width: 680, height: 520)

    public init(controller: SessionController, density: ThreadDensity, skillNames: Set<String> = [],
                onShowTask: @escaping (String) -> Void = { _ in },
                onOpenFile: @escaping (FileChange) -> Void = { _ in }) {
        self.controller = controller
        self.density = density
        self.skillNames = skillNames
        self.onShowTask = onShowTask
        self.onOpenFile = onOpenFile
    }

    private var model: SessionModel { controller.model }

    private var lastSentMessageID: UUID? {
        for item in model.items.reversed() {
            if case .user(let message) = item { return message.id }
        }
        return nil
    }

    public var body: some View {
        let rows = ThreadRows.build(model: model, density: density)
        let running = RunningTurn(model: model)
        ScrollView {
            stack(isLazy: stackChoice.isLazy(controller, density, rowCount: rows.count)) {
                ForEach(rows) { row in
                    rowView(row, running: running)
                }
                footer(showsWorking: model.isTurnRunning && !rows.contains(where: \.isRunningWork),
                       startedAt: running.startedAt)
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .background { ReaderScrollObserver { follow.readerScrolled($0) } }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height,
                          offset: geometry.contentOffset.y + geometry.contentInsets.top,
                          distanceFromBottom: geometry.contentSize.height - geometry.visibleRect.maxY)
        } action: { _, new in
            if follow.scrolled(to: new) { scrollToBottomSoon() }
        }
        .onChange(of: ScrollTrigger(rows: rows, model: model, running: running)) {
            if follow.isFollowing { scrollToBottomSoon() }
        }
        .onChange(of: lastSentMessageID) { _, id in
            guard id != nil else { return }
            follow.readerSent()
            scrollToBottomSoon()
        }
        .environment(\.rowToggleRelay, rowToggles)
        .onAppear { rowToggles.onToggle = readerToggledRow }
        .onChange(of: ObjectIdentifier(controller)) {
            undo = UndoFlow()
            shownImage = nil
            scrollPosition = ScrollPosition(edge: .bottom)
            follow = ScrollFollow()
        }
        .sheet(item: $shownImage) { shown in
            ImageViewer(attachment: shown.attachment, source: shown.source,
                        size: CGSize(width: max(420, viewport.width - 80), height: max(320, viewport.height - 60)))
        }
        .alert("Undo this reply?", isPresented: undo.isConfirmingBinding, presenting: undo.confirming) { plan in
            Button("Undo", role: .destructive) { undo.confirm(plan, controller: controller) }
            Button("Cancel", role: .cancel) { undo.cancel() }
        } message: { plan in
            Text(verbatim: UndoFlow.confirmation(for: plan, folder: controller.request.folder))
        }
    }

    // See docs/notes/implementation-notes.md#following-the-thread
    @ViewBuilder
    private func stack(isLazy: Bool, @ViewBuilder rows: () -> some View) -> some View {
        if isLazy {
            LazyVStack(alignment: .leading, spacing: 22, content: rows)
        } else {
            VStack(alignment: .leading, spacing: 22, content: rows)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ThreadRow, running: RunningTurn) -> some View {
        switch row {
        case .user(_, let text, let attachments, let isCommand, let isQueued, let sentAt):
            UserMessageView(text: text, attachments: attachments, isCommand: isCommand, isQueued: isQueued,
                            sentAt: sentAt, skillNames: skillNames, bytes: bytes(of:), onOpenImage: open)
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
                             onOpen: onOpenFile)
        case .notice(_, let kind, let text):
            NoticeRowView(kind: kind, text: text)
        case .commandOutput(_, let text):
            CommandOutputView(text: text)
        case .taskChips(_, let chips):
            TaskChipsView(chips: chips, onShow: onShowTask)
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
        case .commandOutput(_, let text):
            CommandOutputView(text: text)
        case .user(let message):
            UserMessageView(text: message.text, isQueued: false, sentAt: message.sentAt, skillNames: skillNames)
        }
    }

    private func bytes(of attachment: ThreadAttachment) -> Data? {
        for item in model.items.reversed() {
            guard case .user(let message) = item,
                  let match = message.attachments.first(where: { $0.id == attachment.id }) else { continue }
            return match.data
        }
        return nil
    }

    private func open(_ attachment: ThreadAttachment) {
        shownImage = ShownImage(attachment: attachment,
                                source: ImageSource(attachment, bytes: { bytes(of: attachment) }))
    }

    @ViewBuilder
    private func footer(showsWorking: Bool, startedAt: Date?) -> some View {
        if showsWorking {
            HStack(spacing: 8) {
                PulseRingView()
                // An overlay, so a tick lays out no row; see docs/notes/implementation-notes.md#following-the-thread
                Text(verbatim: WorkSummaryView.workingLine(tool: nil, elapsedMs: nil))
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) { WorkingLabel(startedAt: startedAt) }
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
            if follow.isFollowing { scrollPosition.scrollTo(edge: .bottom) }
        }
    }

    private func readerToggledRow(expanding: Bool) {
        let toggle = follow.readerToggledRow(expanding: expanding)
        // A point position stops the initial bottom anchor from pinning the end as the row grows.
        if expanding, let offset = follow.offset { scrollPosition.scrollTo(y: offset) }
        Task {
            try? await Task.sleep(for: ScrollFollow.toggleSettleTime)
            follow.toggleSettled(toggle)
        }
    }
}

// MARK: - Rows

private struct ShownImage: Identifiable {
    let attachment: ThreadAttachment
    let source: ImageSource
    var id: UUID { attachment.id }
}

/// The turn that is running now; see docs/notes/implementation-notes.md#turns-in-the-model
struct RunningTurn {
    let itemIDs: Set<String>
    let startedAt: Date?
    /// The turn's last item while it is text or thinking still being written.
    let streamingItemID: String?
    /// All text and thinking of the turn, in UTF-8 bytes.
    let textLength: Int
    let toolResultCount: Int

    init(model: SessionModel) {
        guard model.isTurnRunning, let turn = model.turns.last, turn.outcome == nil else {
            itemIDs = []
            startedAt = nil
            streamingItemID = nil
            textLength = 0
            toolResultCount = 0
            return
        }
        itemIDs = Set(turn.itemIDs)
        startedAt = turn.startedAt
        var length = 0
        var results = 0
        var streaming: String?
        for item in model.items where itemIDs.contains(item.id) {
            switch item {
            case .assistant(_, let text), .thinking(_, let text, _):
                length += text.utf8.count
                if item.id == turn.itemIDs.last { streaming = item.id }
            case .commandOutput(_, let text):
                length += text.utf8.count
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
    /// In `ScrollPosition`'s terms: the content offset plus the top inset.
    let offset: CGFloat
    let distanceFromBottom: CGFloat
}

// See docs/notes/implementation-notes.md#following-the-thread
nonisolated struct ScrollFollow: Equatable {
    static let threshold: CGFloat = 120
    static let bottomSlack: CGFloat = 1
    static let toggleSettleTime = Duration.milliseconds(350)

    private(set) var isFollowing = true
    private(set) var offset: CGFloat?
    /// Which way the reader last turned the wheel in the scroll under way; it counts even when nothing moves.
    private var isWheelTurnedUp: Bool?
    private var distanceFromBottom: CGFloat = 0
    private var toggleCount = 0
    /// Set while a reader's toggle settles: whether the thread follows if the end is then in view.
    private var followsIfToggleEndsAtTheEnd: Bool?

    private var isAtTheEnd: Bool { distanceFromBottom <= Self.bottomSlack }

    mutating func readerScrolled(_ scroll: ReaderScroll) {
        switch scroll {
        case .wheel(let isUp, let isSlight):
            isWheelTurnedUp = isUp
            if isUp, !isSlight { stopFollowing() }
            if !isUp, isAtTheEnd { follow() }
        case .key:
            isWheelTurnedUp = nil
        case .moved(let delta, let distance):
            distanceFromBottom = distance
            let isUp = delta < 0
            guard delta != 0, isWheelTurnedUp ?? isUp == isUp else { return }
            followsIfToggleEndsAtTheEnd = nil
            if isUp, !isAtTheEnd {
                isFollowing = false
            } else if !isUp, distance < Self.threshold {
                isFollowing = true
            }
        case .ended:
            if isWheelTurnedUp != true, isAtTheEnd { follow() }
            isWheelTurnedUp = nil
        }
    }

    /// Returns whether the thread should scroll to its end.
    mutating func scrolled(to metrics: ScrollMetrics) -> Bool {
        offset = metrics.offset
        distanceFromBottom = metrics.distanceFromBottom
        return isFollowing && !isAtTheEnd
    }

    mutating func readerSent() {
        isWheelTurnedUp = nil
        follow()
    }

    /// Returns the toggle to pass to `toggleSettled` once the row has its new height.
    mutating func readerToggledRow(expanding: Bool) -> Int {
        toggleCount += 1
        isWheelTurnedUp = nil
        let wasFollowing = isFollowing || followsIfToggleEndsAtTheEnd == true
        if expanding {
            followsIfToggleEndsAtTheEnd = wasFollowing
            isFollowing = false
        } else if wasFollowing {
            follow()
        } else {
            followsIfToggleEndsAtTheEnd = true
        }
        return toggleCount
    }

    mutating func toggleSettled(_ toggle: Int) {
        guard toggle == toggleCount, let followsIfAtTheEnd = followsIfToggleEndsAtTheEnd else { return }
        followsIfToggleEndsAtTheEnd = nil
        isFollowing = followsIfAtTheEnd && isAtTheEnd
    }

    private mutating func follow() {
        followsIfToggleEndsAtTheEnd = nil
        isFollowing = true
    }

    private mutating func stopFollowing() {
        followsIfToggleEndsAtTheEnd = nil
        isFollowing = false
    }
}

/// Lets an expandable row tell the thread that the reader, not the agent, changed its height.
final class RowToggleRelay {
    var onToggle: (_ expanding: Bool) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var rowToggleRelay: RowToggleRelay?
}

/// Whether a thread is too long to lay out whole. Settled when it is first shown: a switch would rebuild every row.
@MainActor final class ThreadStackChoice {
    static let longestWhole = 200

    private var settled: (thread: ObjectIdentifier, density: ThreadDensity, isLazy: Bool)?

    func isLazy(_ controller: SessionController, _ density: ThreadDensity, rowCount: Int) -> Bool {
        let thread = ObjectIdentifier(controller)
        if let settled, settled.thread == thread, settled.density == density { return settled.isLazy }
        let isLazy = rowCount > Self.longestWhole
        settled = (thread, density, isLazy)
        return isLazy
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
