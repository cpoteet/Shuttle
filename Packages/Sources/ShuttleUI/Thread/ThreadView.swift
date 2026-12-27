// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MessageListView.swift, Apache License 2.0. Changed: rows from ThreadRows, Shuttle rows, footer and undo flow, no older-message fold, session fade, web preview or empty state.

import ShuttleCore
import SwiftUI

public struct ThreadView: View {
    private let controller: SessionController
    private let density: ThreadDensity
    private let skillNames: Set<String>
    private let flight: SendFlight?
    private let onShowTask: (String) -> Void
    private let onOpenFile: (FileChange) -> Void
    private let folderThread: FolderThread
    private let otherSessions: OtherSessions
    private let isStart: Bool
    private let forks: ThreadForks?
    private let edit: MessageEdit?
    private let intake: AttachmentIntake?
    private let target: ThreadTarget?
    private let onTarget: (ThreadTarget) -> Void

    @State private var scrollPosition = ScrollPosition()
    @State private var follow = ScrollFollow()
    @State private var end = ThreadEnd()
    @State private var throttle = ScrollThrottle()
    @State private var rowToggles = RowToggleRelay()
    @State private var imageRelay = ImageRelay()
    @State private var stackChoice = ThreadStackChoice()
    @State private var undo = UndoFlow()
    @State private var shownImage: ShownImage?
    @State private var viewport = CGSize(width: 680, height: 520)
    @State private var ride = EndRide()
    @State private var replyHover = ReplyHover()
    @State private var jump: ThreadJump
    @State private var metrics = LatestMetrics()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// With `isStart`, `SessionStart` lies over the thread and says what went wrong.
    public init(controller: SessionController, density: ThreadDensity, skillNames: Set<String> = [],
                flight: SendFlight? = nil, onShowTask: @escaping (String) -> Void = { _ in },
                onOpenFile: @escaping (FileChange) -> Void = { _ in }, folderThread: FolderThread = .navy,
                otherSessions: OtherSessions = OtherSessions(), isStart: Bool = false,
                forks: ThreadForks? = nil, edit: MessageEdit? = nil, intake: AttachmentIntake? = nil,
                target: ThreadTarget? = nil, onTarget: @escaping (ThreadTarget) -> Void = { _ in }) {
        self.init(controller: controller, density: density, skillNames: skillNames, flight: flight,
                  onShowTask: onShowTask, onOpenFile: onOpenFile, folderThread: folderThread,
                  otherSessions: otherSessions, isStart: isStart, forks: forks, edit: edit, intake: intake,
                  target: target, onTarget: onTarget, jump: ThreadJump())
    }

    init(controller: SessionController, density: ThreadDensity, skillNames: Set<String> = [],
         flight: SendFlight? = nil, onShowTask: @escaping (String) -> Void = { _ in },
         onOpenFile: @escaping (FileChange) -> Void = { _ in }, folderThread: FolderThread = .navy,
         otherSessions: OtherSessions = OtherSessions(), isStart: Bool = false, forks: ThreadForks? = nil,
         edit: MessageEdit? = nil, intake: AttachmentIntake? = nil, target: ThreadTarget?,
         onTarget: @escaping (ThreadTarget) -> Void = { _ in }, jump: ThreadJump) {
        self.controller = controller
        self.density = density
        self.skillNames = skillNames
        self.flight = flight
        self.onShowTask = onShowTask
        self.onOpenFile = onOpenFile
        self.folderThread = folderThread
        self.otherSessions = otherSessions
        self.isStart = isStart
        self.forks = forks
        self.edit = edit
        self.intake = intake
        self.target = target
        self.onTarget = onTarget
        _jump = State(initialValue: jump)
    }

    private var model: SessionModel { controller.model }

    private var lastSentMessageID: UUID? {
        for item in model.items.reversed() {
            if case .user(let message) = item { return message.id }
        }
        return nil
    }

    public var body: some View {
        let rows = ThreadRows.build(model: model, density: density, offersForks: forks != nil, forked: forks?.origin)
        let openers = Set(model.turns.lazy.filter { $0.origin == .user }.compactMap(\.userMessageID))
        let footers = rows.replyFooters(openedBy: openers)
        let canEdit = edit != nil && controller.canEditMessages
        let editedID = edit?.messageID.flatMap { model.message($0) == nil ? nil : $0 }
        let editedRow = editedID.flatMap { id in rows.firstIndex { $0.isMessage(id) } }
        let running = RunningTurn(model: model)
        let isWaiting = !model.pendingApprovals.isEmpty
        let lastSent = lastSentMessageID
        let pause = rows.openPauseID
        // See docs/notes/implementation-notes.md#opening-at-a-message
        let jumping = jump.goal
        ScrollView {
            stack(isLazy: stackChoice.isLazy(controller, density, rowCount: rows.count)) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let isGoal = jumping != nil && row.id == jumping?.rowID
                    let box = PlainBox {
                        rowView(row, place: RowPlace(
                                    replyID: footers[row.id],
                                    isEdited: index == editedRow, isDimmed: editedRow.map { index > $0 } ?? false,
                                    canFork: forks != nil && row.isMessage(among: openers),
                                    canEdit: canEdit && row.isMessage(among: openers),
                                    isFound: isGoal && jumping?.isMarked == true),
                                running: running, isWaiting: isWaiting && row.isRunningWork,
                                canContinue: row.id == pause && otherSessions.isPaused,
                                flight: row.isMessage(lastSent) ? flight : nil)
                    }
                    if isGoal, let jumping {
                        box.background { FoundRow(isMarked: jumping.isMarked && !row.isBubble, onMove: jump.goalMoved) }
                    } else {
                        box
                    }
                }
                footer(showsWorking: model.isTurnRunning && !rows.contains(where: \.isRunningWork),
                       startedAt: running.startedAt, isWaiting: isWaiting)
                    .opacity(editedRow == nil ? 1 : RowPlace.dimmed)
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .background { ReaderScrollObserver(ride: ride, onScroll: readerScrolled) }
            .coordinateSpace(.thread)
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
            metrics.latest = new
            if follow.scrolled(to: new) { scrollToBottomSoon() }
            end.update(isAway: follow.isAway && !ride.isUnderWay)
        }
        .onChange(of: ScrollTrigger(rows: rows, model: model, running: running, lastSentID: lastSent)) { old, new in
            if let id = new.lastSentID, id != old.lastSentID {
                messageSent(id, isLong: rows.count > ThreadStackChoice.longestToRide)
            } else if follow.isFollowing {
                scrollToBottomSoon()
            }
            if new.hasNews(since: old) { end.newsArrived() }
        }
        .onChange(of: target, initial: true) { goToTarget(among: rows) }
        .onChange(of: editedID) { _, id in if id != nil { editorOpened() } }
        .onChange(of: model.pendingApprovals.isEmpty) { _, isEmpty in
            if !isEmpty, follow.isFollowing { rideToTheEnd() }
        }
        .overlay(alignment: .bottom) { JumpToLatest(end: end, onJump: goToTheEnd) }
        .environment(\.rowToggleRelay, rowToggles)
        .environment(\.imageRelay, imageRelay)
        .environment(\.agentName, controller.agentName)
        .onAppear {
            rowToggles.onToggle = readerToggledRow
            rowToggles.onOpenPill = readerOpenedPill
            imageRelay.onOpen = { shownImage = ShownImage(attachment: $0, source: $1) }
        }
        .onChange(of: ObjectIdentifier(controller)) {
            jump.cancel()
            undo = UndoFlow()
            shownImage = nil
            scrollPosition = ScrollPosition(edge: .bottom)
            follow = ScrollFollow()
            end.update(isAway: false)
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

    private func rowView(_ row: ThreadRow, place: RowPlace, running: RunningTurn, isWaiting: Bool, canContinue: Bool,
                         flight: SendFlight?) -> some View {
        ThreadRowView(row: row, thread: ObjectIdentifier(controller), folder: controller.request.folder,
                      agentName: controller.agentName, skillNames: skillNames,
                      isRunning: row.itemID.map(running.itemIDs.contains) ?? false, isWaiting: isWaiting,
                      streamingItemID: row.isRunningNow(running) ? running.streamingItemID : nil,
                      undo: undoState(of: row), sendNow: sendNowState(of: row), flight: flight,
                      folderThread: folderThread, isLinked: row.sessionLine.map(otherSessions.isLinked) ?? false,
                      isNew: row.sessionLine.map { "session-" + $0.id == model.newItemID } ?? false,
                      canContinue: canContinue, place: place, replyHover: replyHover, editor: editor,
                      actions: ThreadRowActions(bytes: bytes(of:), openImage: open, openFile: onOpenFile,
                                                showTask: onShowTask,
                                                undo: { undo.start(turnID: $0, controller: controller) },
                                                allowBlocked: { id in Task { await controller.allowBlocked(id) } },
                                                sendNow: { Task { await controller.sendNow() } },
                                                otherSessions: otherSessions, edit: beginEdit,
                                                copyReply: copyReply,
                                                fork: { forks?.onFork($0) }, openOrigin: { forks?.onOpenOrigin() }))
            .equatable()
    }

    private func editor(_ messageID: UUID) -> MessageEditor? {
        edit.map {
            MessageEditor(edit: $0, messageID: messageID, controller: controller, intake: intake,
                          skillNames: skillNames)
        }
    }

    private func copyReply(endingWith turnID: String) {
        if let text = model.replyText(endingWith: turnID) { UserMessageView.copy(text) }
    }

    private func beginEdit(_ messageID: UUID) {
        guard let message = model.message(messageID) else { return }
        edit?.begin(message)
    }

    // See docs/notes/implementation-notes.md#opening-at-a-message
    private func goToTarget(among rows: [ThreadRow]) {
        guard let target else { return }
        onTarget(target)
        guard let id = ThreadJump.rowID(for: target.itemID, in: rows, model: model) else { return }
        ride.stop()
        follow.stopFollowing()
        jump.go(to: id, among: rows.map(\.id), metrics: { metrics.latest }, scroll: { step in
            switch step {
            case .row(let id): scrollPosition.scrollTo(id: id, anchor: .top)
            case .offset(let offset): scrollPosition.scrollTo(y: offset)
            }
        }, onLanding: { end.update(isAway: follow.isAway) })
    }

    /// A reply that goes on must not scroll the editor away.
    private func editorOpened() {
        jump.cancel()
        ride.stop()
        follow.stopFollowing()
        if let offset = follow.offset { scrollPosition.scrollTo(y: offset) }
        end.update(isAway: follow.isAway)
    }

    private func sendNowState(of row: ThreadRow) -> SendNowState? {
        guard case .user(_, _, _, _, isQueued: true, _) = row, controller.canSendNow else { return nil }
        return model.isSendingNow ? .sending : .offered
    }

    private func undoState(of row: ThreadRow) -> RowUndoState? {
        guard case .changedFiles(let turnID, _, _) = row else { return nil }
        return RowUndoState(availability: controller.undoAvailability(turnID: turnID),
                            isUndoing: undo.busyTurnID == turnID, isLocked: undo.isBusy, error: undo.errors[turnID])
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
    private func footer(showsWorking: Bool, startedAt: Date?, isWaiting: Bool) -> some View {
        if showsWorking {
            WorkingPill(isWaiting: isWaiting, startedAt: startedAt)
                .id("footer-working")
        }
        if let error = model.lastError, !isStart {
            Text(verbatim: error)
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ShuttleTheme.error)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("footer-error")
        }
        if model.hasEnded, !isStart {
            Text("Session ended.")
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .id("footer-ended")
        }
    }

    private func goToTheEnd() {
        jump.cancel()
        follow.readerFollows()
        end.update(isAway: false)
        scrollToBottomSoon()
    }

    private func messageSent(_ id: UUID, isLong: Bool) {
        jump.cancel()
        let rides = !isLong && (follow.isFollowing || follow.isWithin(viewport.height))
        follow.readerFollows()
        end.update(isAway: false)
        flight?.arrive(id)
        if rides { rideToTheEnd(.send) } else { scrollToBottomSoon() }
    }

    // See docs/notes/implementation-notes.md#following-the-thread
    private func rideToTheEnd(_ motion: Motion = .move) {
        guard !reduceMotion else { return scrollToBottomSoon() }
        ride.start(motion, while: { follow.isFollowing }, onEnd: { _ in scrollToBottomSoon() })
    }

    private func scrollToBottomSoon() {
        guard !ride.isUnderWay, throttle.request() else { return }
        if follow.isFollowing { scrollPosition.scrollTo(edge: .bottom) }
        endThrottleSoon()
    }

    private func endThrottleSoon() {
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            if throttle.fired() { scrollToBottomSoon() }
        }
    }

    private func readerScrolled(_ scroll: ReaderScroll) {
        if case .wheel(_, isSlight: true) = scroll {} else { jump.cancel() }
        follow.readerScrolled(scroll)
        end.update(isAway: follow.isAway)
        let wasRiding = ride.isUnderWay
        if scroll != .ended { ride.stop() }
        // The key's first movement comes a moment later, and a scroll to the end before it would cancel it.
        guard scroll == .key else {
            if wasRiding, follow.isFollowing { scrollToBottomSoon() }
            return
        }
        throttle.wait()
        // For a key that moves nothing here, such as an arrow in the message box.
        if wasRiding { _ = throttle.request() }
        endThrottleSoon()
    }

    // See docs/notes/implementation-notes.md#following-the-thread
    private func readerOpenedPill(at top: CGFloat) {
        jump.cancel()
        _ = follow.readerToggledRow(expanding: true)
        if let offset = follow.offset { scrollPosition.scrollTo(y: offset) }
        ride.start(reduceMotion ? .quick : .move, keepingInView: top - 12, glides: !reduceMotion,
                   while: { true }) { isAtTheEnd in
            // A message sent meanwhile follows, wherever this ended.
            if isAtTheEnd || follow.isFollowing { return goToTheEnd() }
            follow.stopFollowing()
            end.update(isAway: follow.isAway)
        }
    }

    private func readerToggledRow(expanding: Bool) {
        jump.cancel()
        let toggle = follow.readerToggledRow(expanding: expanding)
        // A point position stops the initial bottom anchor from pinning the end as the row grows.
        if expanding, let offset = follow.offset { scrollPosition.scrollTo(y: offset) }
        settle(toggle)
    }

    private func settle(_ toggle: Int) {
        Task {
            try? await Task.sleep(for: ScrollFollow.toggleSettleTime)
            follow.toggleSettled(toggle)
            end.update(isAway: follow.isAway)
        }
    }
}

// MARK: - Rows

private struct RowUndoState: Equatable {
    let availability: UndoAvailability?
    let isUndoing: Bool
    let isLocked: Bool
    let error: String?
}

private struct ThreadRowActions {
    let bytes: (ThreadAttachment) -> Data?
    let openImage: (ThreadAttachment) -> Void
    let openFile: (FileChange) -> Void
    let showTask: (String) -> Void
    let undo: (String) -> Void
    let allowBlocked: (String) -> Void
    let sendNow: () -> Void
    let otherSessions: OtherSessions
    let edit: (UUID) -> Void
    let copyReply: (String) -> Void
    let fork: (ForkPlace) -> Void
    let openOrigin: () -> Void
}

/// What a row's surroundings make of it.
private struct RowPlace: Equatable {
    static let dimmed = 0.4

    /// The reply whose footer it shows when hovered.
    let replyID: String?
    let isEdited: Bool
    let isDimmed: Bool
    let canFork: Bool
    let canEdit: Bool
    /// A search led here.
    let isFound: Bool
}

/// Not state the view reads, so scrolling never rebuilds the thread.
private final class LatestMetrics {
    var latest: ScrollMetrics?
}

/// Where a session is forked.
public enum ForkPlace: Equatable, Sendable {
    /// The message goes to the copy's message box.
    case before(UUID)
    /// After this turn's reply.
    case after(turnID: String)
}

/// Lets a thread be forked, and says what it was forked from itself.
public struct ThreadForks {
    let origin: ForkedPart?
    let onFork: (ForkPlace) -> Void
    let onOpenOrigin: () -> Void

    public init(origin: ForkedPart? = nil, onFork: @escaping (ForkPlace) -> Void,
                onOpenOrigin: @escaping () -> Void = {}) {
        self.origin = origin
        self.onFork = onFork
        self.onOpenOrigin = onOpenOrigin
    }
}

/// Equatable, so an update of the thread builds only the rows it changed. The actions are the same for one thread.
private struct ThreadRowView: View, Equatable {
    let row: ThreadRow
    let thread: ObjectIdentifier
    let folder: URL
    let agentName: String
    let skillNames: Set<String>
    let isRunning: Bool
    let isWaiting: Bool
    let streamingItemID: String?
    let undo: RowUndoState?
    let sendNow: SendNowState?
    let flight: SendFlight?
    let folderThread: FolderThread
    let isLinked: Bool
    let isNew: Bool
    let canContinue: Bool
    let place: RowPlace
    let replyHover: ReplyHover
    let editor: (UUID) -> MessageEditor?
    let actions: ThreadRowActions

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.thread == rhs.thread && lhs.isRunning == rhs.isRunning
            && lhs.isWaiting == rhs.isWaiting && lhs.streamingItemID == rhs.streamingItemID
            && lhs.undo == rhs.undo && lhs.sendNow == rhs.sendNow && lhs.flight === rhs.flight
            && lhs.folder == rhs.folder && lhs.agentName == rhs.agentName && lhs.skillNames == rhs.skillNames
            && lhs.folderThread == rhs.folderThread && lhs.isLinked == rhs.isLinked && lhs.isNew == rhs.isNew
            && lhs.canContinue == rhs.canContinue && lhs.place == rhs.place
    }

    var body: some View {
        content
            .opacity(place.isDimmed ? RowPlace.dimmed : 1)
            .animation(Motion.quick.fade(), value: place.isDimmed)
            .shows(footerOf: place.replyID, in: replyHover)
            .allowsHitTesting(!place.isDimmed)
    }

    @ViewBuilder
    private var content: some View {
        switch row {
        case .user(let id, _, _, _, _, _) where place.isEdited:
            editor(id)
        case .user(let id, let text, let attachments, let isCommand, let isQueued, let sentAt):
            UserMessageView(text: text, attachments: attachments, isCommand: isCommand, isQueued: isQueued,
                            sentAt: sentAt, skillNames: skillNames, bytes: actions.bytes, onOpenImage: actions.openImage,
                            sendNow: sendNow, onSendNow: actions.sendNow, flight: flight, id: id,
                            onFork: place.canFork ? { actions.fork(.before(id)) } : nil,
                            onEdit: place.canEdit ? { actions.edit(id) } : nil, isFound: place.isFound)
        case .replyFooter(let turnID, let hasText):
            ReplyFooter(turnID: turnID, hover: replyHover, onCopy: hasText ? { actions.copyReply(turnID) } : nil,
                        onFork: { actions.fork(.after(turnID: turnID)) })
        case .forked(let title):
            ForkLine(title: title, onOpen: actions.openOrigin)
        case .item(let item):
            itemView(item)
        case .work(_, let summary, let items, let isRunning, let startedAt):
            WorkSummaryView(summary: summary, items: items, isRunning: isRunning, isWaiting: isWaiting,
                            streamingItemID: streamingItemID, startedAt: startedAt, folder: folder)
        case .changedFiles(let turnID, let files, let ranCommands):
            ChangedFilesCard(files: files, folder: folder, agentName: agentName, availability: undo?.availability,
                             ranCommands: ranCommands, isUndoing: undo?.isUndoing ?? false,
                             undoLocked: undo?.isLocked ?? false, error: undo?.error,
                             onUndo: { actions.undo(turnID) }, onOpen: actions.openFile)
        case .notice(let id, let kind, let text):
            NoticeRowView(kind: kind, text: text) { actions.allowBlocked(id.replacing(/^notice-/, with: "")) }
        case .commandOutput(_, let text):
            CommandOutputView(text: text)
        case .taskChips(_, let chips):
            TaskChipsView(chips: chips, onShow: actions.showTask)
        case .session(let line):
            sessionLine(line)
        case .new:
            NewDivider(thread: folderThread)
        }
    }

    private func sessionLine(_ line: SessionLine) -> some View {
        SessionLineView(line: line, isLinked: isLinked, isNew: isNew, onOpen: { actions.otherSessions.onOpen(line) },
                        onContinue: canContinue ? actions.otherSessions.onContinue : nil)
    }

    @ViewBuilder
    private func itemView(_ item: ThreadItem) -> some View {
        switch item {
        case .assistant(_, let text):
            MarkdownView(text, isStreaming: streamingItemID == item.id)
                .textSelection(.enabled)
        case .thinking(_, let text, let durationMs):
            ThinkingRowView(text: text, durationMs: durationMs, isStreaming: streamingItemID == item.id)
        case .tool(let call, let result) where call.kind == .image:
            GeneratedImageView(result: result, isRunning: isRunning)
        case .tool(let call, let result?) where call.kind == .sentFiles && !result.outputs.isEmpty:
            SentFilesView(call: call, result: result)
        case .tool(let call, let result?) where call.kind == .drawing && !result.outputs.isEmpty:
            ForEach(Array(result.outputs.enumerated()), id: \.offset) { _, output in
                if case .drawing(let title, let code) = output { DrawingView(title: title, code: code) }
            }
        case .tool(let call, let result):
            ToolRowView(call: call, result: result, isRunning: isRunning)
        case .notice(let id, let kind, let text):
            NoticeRowView(kind: kind, text: text) { actions.allowBlocked(id) }
        case .commandOutput(_, let text):
            CommandOutputView(text: text)
        case .session(let line):
            sessionLine(line)
        case .user(let message):
            UserMessageView(text: message.text, isQueued: false, sentAt: message.sentAt, skillNames: skillNames)
        }
    }
}

/// What a thread can do with the sessions its lines name.
public struct OtherSessions {
    let isLinked: (SessionLine) -> Bool
    let onOpen: (SessionLine) -> Void
    /// Whether Shuttle still holds this family's sessions.
    let isPaused: Bool
    let onContinue: () -> Void

    public init(isLinked: @escaping (SessionLine) -> Bool = { _ in false },
                onOpen: @escaping (SessionLine) -> Void = { _ in }, isPaused: Bool = true,
                onContinue: @escaping () -> Void = {}) {
        self.isLinked = isLinked
        self.onOpen = onOpen
        self.isPaused = isPaused
        self.onContinue = onContinue
    }
}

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
            case .user, .notice, .session:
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
    let lastSentID: UUID?
    let runningTextLength: Int
    let itemCount: Int
    let runningToolResults: Int
    let isTurnRunning: Bool
    let lastError: String?
    let hasEnded: Bool

    init(rows: [ThreadRow], model: SessionModel, running: RunningTurn, lastSentID: UUID? = nil) {
        count = rows.count
        self.lastSentID = lastSentID
        lastID = rows.last?.id
        runningTextLength = running.textLength
        itemCount = model.items.count
        runningToolResults = running.toolResultCount
        isTurnRunning = model.isTurnRunning
        lastError = model.lastError
        hasEnded = model.hasEnded
    }

    /// Whether the agent added something; a change of density alone doesn't. A reply's last text can come with its end.
    func hasNews(since old: ScrollTrigger) -> Bool {
        itemCount > old.itemCount || runningTextLength > old.runningTextLength
            || runningToolResults > old.runningToolResults || lastError != nil && lastError != old.lastError
            || hasEnded && !old.hasEnded || old.isTurnRunning && !isTurnRunning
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

    var isAway: Bool { !isFollowing && distanceFromBottom > Self.threshold }

    func isWithin(_ distance: CGFloat) -> Bool { distanceFromBottom <= distance }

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

    /// A sent message, the jump button or a pill that opens.
    mutating func readerFollows() {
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

    mutating func stopFollowing() {
        followsIfToggleEndsAtTheEnd = nil
        isFollowing = false
    }
}

/// Lets an expandable row tell the thread that the reader, not the agent, changed its height.
final class RowToggleRelay {
    var onToggle: (_ expanding: Bool) -> Void = { _ in }
    /// The pill ends the thread, so its steps open out of view unless the thread moves with them.
    var onOpenPill: (_ top: CGFloat) -> Void = { _ in }
}

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// All of the thread's content, so a place in it doesn't change as the thread scrolls.
    nonisolated static var thread: Self { .named("thread") }
}

extension EnvironmentValues {
    @Entry var rowToggleRelay: RowToggleRelay?
}

/// Whether a thread is too long to lay out whole. Settled when it is first shown: a switch would rebuild every row.
@MainActor final class ThreadStackChoice {
    static let longestWhole = 400
    /// Every step of a scroll costs with each row laid out, so a longer thread jumps to a sent message.
    static let longestToRide = 60

    private var settled: (thread: ObjectIdentifier, density: ThreadDensity, isLazy: Bool)?

    func isLazy(_ controller: SessionController, _ density: ThreadDensity, rowCount: Int) -> Bool {
        let thread = ObjectIdentifier(controller)
        if let settled, settled.thread == thread, settled.density == density { return settled.isLazy }
        let isLazy = rowCount > Self.longestWhole
        settled = (thread, density, isLazy)
        return isLazy
    }
}

/// A request goes at once unless one went, or a wait began, a moment ago; then it goes when the last wait ends.
struct ScrollThrottle {
    private var waits = 0
    private var isAskedAgain = false

    mutating func request() -> Bool {
        guard waits == 0 else {
            isAskedAgain = true
            return false
        }
        wait()
        return true
    }

    mutating func wait() { waits += 1 }

    /// One wait ended; whether a request may go now.
    @discardableResult
    mutating func fired() -> Bool {
        waits -= 1
        guard waits == 0 else { return false }
        defer { isAskedAgain = false }
        return isAskedAgain
    }
}

extension ThreadRow {
    var isRunningWork: Bool {
        if case .work(_, _, _, true, _) = self { true } else { false }
    }

    fileprivate var sessionLine: SessionLine? {
        if case .session(let line) = self { line } else { nil }
    }

    fileprivate var isBubble: Bool {
        if case .user(_, let text, _, _, _, _) = self { !text.isEmpty } else { false }
    }

    fileprivate func isMessage(_ messageID: UUID?) -> Bool {
        if case .user(let id, _, _, _, _, _) = self { id == messageID } else { false }
    }

    fileprivate func isMessage(among ids: Set<UUID>) -> Bool {
        if case .user(let id, _, _, _, _, _) = self { ids.contains(id) } else { false }
    }

    fileprivate var itemID: String? {
        if case .item(let item) = self { item.id } else { nil }
    }

    /// Whether the item being streamed is in this row.
    fileprivate func isRunningNow(_ running: RunningTurn) -> Bool {
        isRunningWork || itemID != nil && itemID == running.streamingItemID
    }
}

extension [ThreadRow] {
    /// By row, the turn whose footer the row's reply has.
    func replyFooters(openedBy openers: Set<UUID>) -> [String: String] {
        var footers: [String: String] = [:]
        var current: String?
        for row in reversed() {
            if case .user(let id, _, _, _, _, _) = row {
                if openers.contains(id) { current = nil }
                continue
            }
            if case .replyFooter(let turnID, _) = row { current = turnID }
            footers[row.id] = current
        }
        return footers
    }

    /// The last pause, unless the user wrote after it, which lifts it.
    var openPauseID: String? {
        for row in reversed() {
            switch row {
            case .user: return nil
            case .session(let line) where line.kind == .paused: return row.id
            default: continue
            }
        }
        return nil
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
