import Foundation
import ShuttleCore
@testable import CodexEngine

/// Plays a capture's server lines through `CodexEventMapper` in file order, as the live session would feed it.
enum MapperHarness {
    struct Run {
        var mapper: CodexEventMapper
        var events: [EngineEvent]
        /// The events each server line produced, by fixture line number (from 1).
        var eventsByLine: [Int: [EngineEvent]]

        func events(from line: Int) -> [EngineEvent] {
            eventsByLine.filter { $0.key >= line }.sorted { $0.key < $1.key }.flatMap(\.value)
        }

        func events(through line: Int) -> [EngineEvent] {
            eventsByLine.filter { $0.key <= line }.sorted { $0.key < $1.key }.flatMap(\.value)
        }
    }

    /// `threadID` defaults to the thread the first `thread/start` or `thread/resume` answer names.
    static func run(_ name: String, threadID: String? = nil, lines override: [FixtureLine]? = nil) throws -> Run {
        let lines = try override ?? FixtureReplay.load(name)
        var methodsByRequestID: [JSONValue: String] = [:]
        var sessionThread = threadID
        var mapper: CodexEventMapper?
        var events: [EngineEvent] = []
        var byLine: [Int: [EngineEvent]] = [:]

        for (offset, line) in lines.enumerated() {
            var produced: [EngineEvent] = []
            switch line.direction {
            case .client:
                if let method = line.method, let id = line.id {
                    methodsByRequestID[id] = method
                } else if line.isResponse, let id = line.id {
                    _ = mapper?.noteAnswered(requestID: CodexEventMapper.requestKey(id))
                }
            case .server:
                if line.isResponse, let id = line.id,
                   ["thread/start", "thread/resume"].contains(methodsByRequestID[id] ?? ""),
                   let result = line.message["result"], let opened = result["thread"]?["id"]?.stringValue {
                    if sessionThread == nil { sessionThread = opened }
                    if mapper == nil, opened == sessionThread {
                        var fresh = CodexEventMapper(threadID: opened)
                        produced = fresh.threadOpened(result)
                        mapper = fresh
                    }
                } else if var current = mapper, let method = line.method {
                    let incoming: CodexIncoming = line.isRequest
                        ? .serverRequest(id: line.id ?? .null, method: method, params: line.params)
                        : .notification(method: method, params: line.params)
                    produced = current.map(incoming)
                    mapper = current
                }
            }
            if !produced.isEmpty {
                byLine[offset + 1] = produced
                events += produced
            }
        }
        guard let mapper else { throw CocoaError(.featureUnsupported) }
        return Run(mapper: mapper, events: events, eventsByLine: byLine)
    }

    /// The server line at `number` (from 1) as the mapper's input.
    static func incoming(_ name: String, line number: Int) throws -> CodexIncoming {
        let line = try FixtureReplay.load(name)[number - 1]
        if line.isRequest { return .serverRequest(id: line.id ?? .null, method: line.method ?? "", params: line.params) }
        return .notification(method: line.method ?? "", params: line.params)
    }

    static func result(_ name: String, line number: Int) throws -> JSONValue {
        try FixtureReplay.load(name)[number - 1].message["result"] ?? .null
    }
}

extension EngineEvent {
    var turnStarted: Bool { if case .turnStarted = self { true } else { false } }
    var turnFinished: TurnUsage? { if case .turnFinished(let usage) = self { usage } else { nil } }
    var toolCall: ToolCall? { if case .toolCall(let call) = self { call } else { nil } }
    var toolResult: ToolResult? { if case .toolResult(let result) = self { result } else { nil } }
    var taskStarted: TaskSnapshot? { if case .taskStarted(let task) = self { task } else { nil } }
    var approval: ApprovalRequest? { if case .approvalRequested(let request) = self { request } else { nil } }
    var notice: (id: String, kind: NoticeKind, text: String)? {
        if case .notice(let id, let kind, let text) = self { (id, kind, text) } else { nil }
    }
    var contextUsage: ContextUsage? { if case .contextUsage(let usage) = self { usage } else { nil } }
    var assistantText: (id: String, text: String)? {
        if case .assistantText(let id, let text) = self { (id, text) } else { nil }
    }
    var userMessageID: UUID? { if case .userMessage(let id, _) = self { id } else { nil } }
    var taskFinished: (id: String, status: TaskStatus)? {
        if case .taskFinished(let id, let status, _, _) = self { (id, status) } else { nil }
    }
    var taskProgress: TaskProgress? { if case .taskProgress(let progress) = self { progress } else { nil } }
}

extension Array where Element: Equatable {
    /// Consecutive repeats collapsed.
    var collapsed: [Element] {
        reduce(into: []) { result, element in if result.last != element { result.append(element) } }
    }
}
