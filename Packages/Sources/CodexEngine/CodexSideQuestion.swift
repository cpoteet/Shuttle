import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#side-chat
struct CodexSideQuestion {
    let threadID: String
    let folder: URL
    let hasNoFolder: Bool
    let model: String?
    let effort: String?
    let serviceTier: JSONValue?

    /// Everything the prompt cache depends on is the session's own.
    var forkParams: JSONValue {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID), "ephemeral": true, "excludeTurns": true, "cwd": .string(folder.path),
            "sandbox": "read-only", "approvalPolicy": "never", "config": CodexLiveSession.threadConfig,
        ]
        params["model"] = model.map(JSONValue.string)
        params["serviceTier"] = serviceTier
        if hasNoFolder { params["developerInstructions"] = .string(CodexNoFolder.instruction) }
        return .object(params)
    }

    static func prompt(_ question: String, after earlier: [SideExchange]) -> String {
        var parts = ["""
            This is a side question from the user, asked beside the conversation above. Answer it directly from what \
            that conversation says. The main agent carries on by itself: do not continue its work, and do not use \
            tools or run commands. A command shown above as interrupted may still be running there. If the \
            conversation doesn't hold the answer, say so and suggest asking in the main conversation.
            """]
        if !earlier.isEmpty {
            parts.append("Earlier side questions and your answers:\n\n" + earlier.map {
                "Question: \($0.question)\nAnswer: \($0.answer)"
            }.joined(separator: "\n\n"))
        }
        parts.append("Side question: \(question)")
        return parts.joined(separator: "\n\n")
    }
}

extension CodexScratchThread {
    /// Asked in a throwaway copy of the thread; cancelling ends the reply.
    func answer(_ question: String, after earlier: [SideExchange], about side: CodexSideQuestion,
                within limit: Duration = .seconds(300)) async throws -> String {
        let asking = Task {
            try await run { connection in
                let copy = try await connection.request("thread/fork", side.forkParams)
                guard let threadID = copy["thread"]?["id"]?.stringValue, threadID != side.threadID else {
                    throw CodexError.rejected(code: 0, message: "the answer names no copy of the thread")
                }
                guard !CodexModes.isLooser(CodexSettings(copy).sandboxType, than: "readOnly") else {
                    throw CodexError.rejected(code: 0, message: "the copy would not be read-only")
                }
                var turn: [String: JSONValue] = [
                    "threadId": .string(threadID),
                    "input": [["type": "text", "text": .string(CodexSideQuestion.prompt(question, after: earlier))]],
                ]
                turn["effort"] = side.effort.map(JSONValue.string)
                _ = try await connection.request("turn/start", .object(turn))
                return try await Self.finishedReply(of: threadID, in: connection)
            }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            asking.cancel()
        }
        defer { timer.cancel() }
        let reply = try await withTaskCancellationHandler { try await asking.value } onCancel: { asking.cancel() }
        let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw SideQuestionRefused("Codex gave no answer. Try again.") }
        return text
    }
}
