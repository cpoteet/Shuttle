// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/CompletedResponseView.swift, Apache License 2.0. Changed: rows built from SessionModel turns, branches on ToolKind, a work row per stretch of tool work.

import Foundation
import ShuttleCore

public nonisolated enum ThreadRow: Identifiable, Equatable, Sendable {
    case user(id: UUID, text: String, attachments: [ThreadAttachment] = [], isCommand: Bool = false, isQueued: Bool,
              sentAt: Date? = nil)
    case item(ThreadItem)
    case work(turnID: String, summary: WorkSummary, items: [ThreadItem], isRunning: Bool, startedAt: Date)
    case changedFiles(turnID: String, files: [FileChange], ranCommands: Bool)
    case notice(id: String, kind: NoticeKind, text: String)
    case commandOutput(id: String, text: String)
    case taskChips(turnID: String, chips: [TaskChip])
    case session(SessionLine)
    /// Above the first row the user hasn't seen.
    case new
    /// Under the last thing said before the user's next message.
    case replyFooter(turnID: String, hasText: Bool)
    case forked(from: String)

    public var id: String {
        switch self {
        case .user(let id, _, _, _, _, _): id.uuidString
        case .item(let item): item.id
        case .work(let turnID, _, let items, _, _): "work-" + turnID + "-" + (items.first?.id ?? "")
        case .changedFiles(let turnID, _, _): "files-" + turnID
        case .notice(let id, _, _): id
        case .commandOutput(let id, _): id
        case .taskChips(let turnID, _): "tasks-" + turnID
        case .session(let line): "session-" + line.id
        case .new: "new"
        case .replyFooter(let turnID, _): "reply-" + turnID
        case .forked: "forked"
        }
    }
}

public nonisolated struct TaskChip: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let startedAt: Date?
    public let isCommand: Bool

    public init(id: String, title: String, startedAt: Date?, isCommand: Bool) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.isCommand = isCommand
    }

    init(_ task: TaskItem) {
        self.init(id: task.id, title: TaskTitle.of(task), startedAt: task.startedAt, isCommand: task.kind == .command)
    }
}

/// An attachment as a row shows it, without its bytes, so comparing rows never compares image data.
public nonisolated struct ThreadAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: Attachment.Kind
    public let name: String
    public let mediaType: String?
    /// nil for a history image; its bytes stay in the model's message.
    public let fileURL: URL?

    public init(_ attachment: Attachment) {
        id = attachment.id
        kind = attachment.kind
        name = attachment.name
        mediaType = attachment.mediaType
        fileURL = attachment.fileURL
    }
}

/// What a fork's thread says about the session it was made from.
public nonisolated struct ForkedPart: Equatable, Sendable {
    let title: String
    /// The last message of the user's that was copied.
    let after: UUID?

    public init(title: String, after: UUID?) {
        self.title = title
        self.after = after
    }
}

// See docs/notes/implementation-notes.md#thread-rows
public enum ThreadRows {
    public static func build(model: SessionModel, density: ThreadDensity, offersForks: Bool = false,
                             forked: ForkedPart? = nil) -> [ThreadRow] {
        let turnIndexByItem = Dictionary(
            model.turns.enumerated().flatMap { index, turn in turn.itemIDs.map { ($0, index) } },
            uniquingKeysWith: { first, _ in first })
        var itemsByTurn = Array(repeating: [ThreadItem](), count: model.turns.count)
        for item in model.items {
            if let index = turnIndexByItem[item.id] { itemsByTurn[index].append(item) }
        }
        var chipsByToolCall: [String: [TaskChip]] = [:]
        for task in model.tasks where task.status == .running && task.isBackground {
            if let toolCallID = task.toolCallID { chipsByToolCall[toolCallID, default: []].append(TaskChip(task)) }
        }
        let plans = model.turns.indices.map { index in
            TurnPlan(turn: model.turns[index], items: itemsByTurn[index], density: density,
                     isRunning: index == model.turns.count - 1 && model.isTurnRunning
                         && model.turns[index].outcome == nil,
                     chipsByToolCall: chipsByToolCall)
        }

        var rows: [ThreadRow] = []
        var stretches: [WorkStretch] = []
        var isStretchOpen = false
        var seen = Array(repeating: 0, count: model.turns.count)
        var copiedEnd = forked?.after == nil && !model.items.isEmpty ? 0 : nil as Int?
        var replyHasText = false
        let lastCopied = forked?.after.flatMap { after in model.turns.firstIndex { $0.userMessageID == after } }
            .map { first in
                (model.turns[(first + 1)...].firstIndex { $0.origin == .user } ?? model.turns.count) - 1
            }
        for item in model.items {
            if item.id == model.newItemID { rows.append(.new) }
            guard let index = turnIndexByItem[item.id] else {
                if let row = row(showing: item, queued: model.queuedMessageIDs) {
                    rows.append(row)
                    isStretchOpen = false
                }
                continue
            }
            let plan = plans[index]
            switch plan.disposition(of: item) {
            case .show:
                if let row = row(showing: item, queued: model.queuedMessageIDs) {
                    rows.append(row)
                    isStretchOpen = false
                }
            case .folded:
                if isStretchOpen, stretches.last?.turnIndex == index {
                    stretches[stretches.count - 1].items.append(item)
                } else {
                    stretches.append(WorkStretch(turnIndex: index, rowIndex: rows.count, items: [item]))
                    isStretchOpen = true
                    rows.append(plan.workRow(of: [item], isActive: false, isOnly: false))
                }
            case .hidden: break
            }
            seen[index] += 1
            guard seen[index] == itemsByTurn[index].count else { continue }
            if !plan.chips.isEmpty { rows.append(.taskChips(turnID: plan.turn.id, chips: plan.chips)) }
            if !plan.changedFiles.isEmpty {
                rows.append(.changedFiles(turnID: plan.turn.id, files: plan.changedFiles,
                                          ranCommands: plan.ranCommands))
            }
            let next = model.turns.indices[(index + 1)...]
                .first { model.turns[$0].origin == .user || !itemsByTurn[$0].isEmpty }
            let endsReply = next.map { model.turns[$0].origin == .user } ?? !model.isTurnRunning
            if plan.turn.origin == .user { replyHasText = false }
            replyHasText = replyHasText || itemsByTurn[index].contains {
                if case .assistant = $0 { !neverShows($0) } else { false }
            }
            if offersForks, endsReply { rows.append(.replyFooter(turnID: plan.turn.id, hasText: replyHasText)) }
            if let lastCopied, index <= lastCopied { copiedEnd = rows.count }
        }
        let stretchCounts = Dictionary(stretches.map { ($0.turnIndex, 1) }, uniquingKeysWith: +)
        for (number, stretch) in stretches.enumerated() {
            rows[stretch.rowIndex] = plans[stretch.turnIndex].workRow(
                of: stretch.items, isActive: isStretchOpen && number == stretches.count - 1 || stretch.isWaiting,
                isOnly: stretchCounts[stretch.turnIndex] == 1)
        }
        if let forked, let copiedEnd { rows.insert(.forked(from: forked.title), at: copiedEnd) }
        return rows
    }

    private static func row(showing item: ThreadItem, queued: Set<UUID>) -> ThreadRow? {
        switch item {
        case .user(let message):
            .user(id: message.id, text: message.text, attachments: message.attachments.map(ThreadAttachment.init),
                  isCommand: message.isCommand, isQueued: queued.contains(message.id), sentAt: message.sentAt)
        case .notice(let id, let kind, let text): .notice(id: "notice-" + id, kind: kind, text: text)
        case .commandOutput(_, let text): neverShows(item) ? nil : .commandOutput(id: item.id, text: text)
        case .session(let line): .session(line)
        case .assistant, .thinking, .tool: neverShows(item) ? nil : .item(item)
        }
    }

    /// Blank text, and checklist calls, which the Activity panel shows instead.
    fileprivate static func neverShows(_ item: ThreadItem) -> Bool {
        switch item {
        case .assistant(_, let text), .thinking(_, let text, _), .commandOutput(_, let text):
            text.allSatisfy(\.isWhitespace)
        case .tool(let call, _): call.kind == .checklist
        case .user, .notice, .session: false
        }
    }
}

/// Tool work with nothing shown between.
private struct WorkStretch {
    let turnIndex: Int
    let rowIndex: Int
    var items: [ThreadItem]

    /// A tool without its result, which a message sent meanwhile can follow.
    var isWaiting: Bool { items.contains { if case .tool(_, nil) = $0 { true } else { false } } }
}

private struct TurnPlan {
    enum Disposition { case show, folded, hidden }

    let turn: TurnRecord
    let changedFiles: [FileChange]
    let ranCommands: Bool
    let chips: [TaskChip]
    private let isRunning: Bool
    private let dispositions: [String: Disposition]

    init(turn: TurnRecord, items: [ThreadItem], density: ThreadDensity, isRunning: Bool,
         chipsByToolCall: [String: [TaskChip]]) {
        self.turn = turn
        self.isRunning = isRunning
        changedFiles = ChangedFiles.shown(items)
        ranCommands = items.contains { if case .tool(let call, _) = $0 { call.kind == .command } else { false } }
        chips = chipsByToolCall.isEmpty ? [] : items.flatMap { item -> [TaskChip] in
            if case .tool(let call, _) = item { chipsByToolCall[call.id] ?? [] } else { [] }
        }
        let shown = items.filter { !ThreadRows.neverShows($0) }
        let answerID = Self.answerID(in: shown, isRunning: isRunning)
        dispositions = Dictionary(
            shown.map { ($0.id, Self.disposition(of: $0, answerID: answerID, density: density)) },
            uniquingKeysWith: { first, _ in first })
    }

    /// The turn's time is all it knows, so only a row that holds all its work names it.
    func workRow(of items: [ThreadItem], isActive: Bool, isOnly: Bool) -> ThreadRow {
        .work(turnID: turn.id, summary: WorkSummary(items: items, durationMs: isOnly ? turn.durationMs : nil),
              items: items, isRunning: isRunning && isActive, startedAt: turn.startedAt)
    }

    func disposition(of item: ThreadItem) -> Disposition {
        dispositions[item.id] ?? .hidden
    }

    /// A running turn's text is its answer only while nothing has followed it.
    private static func answerID(in items: [ThreadItem], isRunning: Bool) -> String? {
        let nonNotices = items.filter { if case .notice = $0 { false } else { true } }
        let candidates = isRunning ? Array(nonNotices.suffix(1)) : nonNotices
        return candidates.last { if case .assistant = $0 { true } else { false } }?.id
    }

    private static func disposition(of item: ThreadItem, answerID: String?, density: ThreadDensity) -> Disposition {
        if density == .full { return .show }
        let work: Disposition = density == .summary ? .folded : .hidden
        switch item {
        case .user, .notice, .commandOutput, .session:
            return .show
        case .assistant:
            return density == .summary || item.id == answerID ? .show : work
        case .thinking:
            return work
        case .tool(let call, let result):
            if let result, result.isError || result.refusedBy != nil { return .show }
            if [.sentFiles, .drawing].contains(call.kind), result?.outputs.isEmpty == false { return .show }
            if call.kind == .question || call.kind == .plan || call.kind == .image { return .show }
            return work
        }
    }
}
