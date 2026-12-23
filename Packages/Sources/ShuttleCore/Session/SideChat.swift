import Foundation
import Observation

/// One earlier question and its answer, sent along with the next question.
public struct SideExchange: Sendable, Equatable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public struct SideQuestionRefused: Error, Equatable, LocalizedError {
    public let reason: String
    public var errorDescription: String? { reason }

    public init(_ reason: String) { self.reason = reason }
}

// See docs/notes/implementation-notes.md#side-chat
@MainActor @Observable
public final class SideChat {
    public enum State: Equatable, Sendable {
        case waiting
        case answered(String)
        case failed(String)
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let question: String
        public internal(set) var state: State
    }

    typealias Ask = @MainActor (_ question: String, _ earlier: [SideExchange]) async throws -> String

    nonisolated static let earlierLimit = 20

    public private(set) var entries: [Entry] = []
    /// What is typed but not asked yet.
    public var draft = ""

    @ObservationIgnored var ask: Ask
    @ObservationIgnored private var asking: Task<Void, Never>?

    init(ask: @escaping Ask) {
        self.ask = ask
    }

    public var isWaiting: Bool { entries.last?.state == .waiting }

    public var exchanges: [SideExchange] {
        entries.compactMap { entry in
            guard case .answered(let answer) = entry.state else { return nil }
            return SideExchange(question: entry.question, answer: answer)
        }
    }

    public func sendDraft() {
        guard !isWaiting else { return }
        let question = draft
        draft = ""
        send(question)
    }

    /// Leaves the draft alone; while an answer is on its way the question waits there, after what is typed.
    public func send(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        guard !isWaiting else {
            draft = draft.allSatisfy(\.isWhitespace) ? question : draft + "\n" + question
            return
        }
        let earlier = Array(exchanges.suffix(Self.earlierLimit))
        let entry = Entry(id: UUID(), question: question, state: .waiting)
        entries.append(entry)
        asking = Task { [weak self, ask] in
            let state: State
            do {
                state = .answered(try await ask(question, earlier))
            } catch {
                state = .failed(error.localizedDescription)
            }
            self?.settle(entry.id, state)
        }
    }

    public func stop() {
        guard let last = entries.last, last.state == .waiting else { return }
        settle(last.id, .failed("Stopped."))
        asking?.cancel()
        asking = nil
    }

    public func clear() {
        stop()
        entries = []
    }

    private func settle(_ id: UUID, _ state: State) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .waiting else { return }
        entries[index].state = state
    }
}
