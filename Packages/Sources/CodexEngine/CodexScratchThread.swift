import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-engine
struct CodexScratchThread {
    let titleLimit: Duration
    private let connect: @Sendable () async throws -> CodexConnection

    init(titleLimit: Duration = .seconds(20), connect: @escaping @Sendable () async throws -> CodexConnection) {
        self.titleLimit = titleLimit
        self.connect = connect
    }

    static func startParams(folder: URL, model: String?) -> JSONValue {
        var params: [String: JSONValue] = ["cwd": .string(folder.path), "ephemeral": true]
        params["model"] = model.map(JSONValue.string)
        return .object(params)
    }

    func defaultsInEffect(model: String?) async throws -> SessionDefaults {
        let params = Self.startParams(folder: FileManager.default.homeDirectoryForCurrentUser, model: model)
        let settings = try await run { CodexSettings(try await $0.request("thread/start", params)) }
        let namesMode = settings.sandboxType != nil && settings.policyName != nil
        return SessionDefaults(model: settings.model, effort: settings.effort,
                               permissionMode: namesMode ? CodexModes.id(for: settings) : nil,
                               fastMode: settings.isFast)
    }

    /// Closes the connection on every path; cancelling closes it at once, which ends the request in flight.
    func run<Value: Sendable>(_ body: @Sendable (CodexConnection) async throws -> Value) async throws -> Value {
        let connection = try await connect()
        return try await withTaskCancellationHandler {
            do {
                try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
                let value = try await body(connection)
                await connection.close()
                return value
            } catch {
                await connection.close()
                throw error
            }
        } onCancel: {
            Task { await connection.close() }
        }
    }
}

// MARK: - Titles

extension CodexScratchThread {
    private static let titleInstructions = "You name conversations. The user's message is the start of a conversation "
        + "with someone else. Reply with only a title for it: 3 to 7 words, in the language of the message, sentence "
        + "case, no quotes, no final period. Don't answer the message and don't use tools."
    // See docs/notes/implementation-notes.md#codex-engine
    private static let titleSchema: JSONValue = [
        "type": "object", "required": ["title"], "additionalProperties": false,
        "properties": ["title": ["type": "string", "description": "A name for the conversation, 3 to 7 words"]],
    ]
    private static let titleFamily = "gpt-luna"
    private static let messageLength = 2_000
    private static let titleLength = 80
    private static let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "„": "“", "«": "»",
                                                         "「": "」", "`": "`"]

    /// Throws when no title came within `titleLimit`.
    func title(for message: String, models: [ModelOption]) async throws -> String? {
        guard message.contains(where: { !$0.isWhitespace }) else { return nil }
        let (model, effort) = Self.titleModel(among: models)
        let writing = Task {
            try await run { try await Self.reply(to: message, model: model, effort: effort, through: $0) }
        }
        let timer = Task {
            try await Task.sleep(for: titleLimit)
            writing.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await writing.value.flatMap(Self.cleaned)
        } onCancel: {
            writing.cancel()
        }
    }

    /// The model gets no tool at all. See docs/notes/implementation-notes.md#codex-engine
    static func titleParams(model: String?) -> [String: JSONValue] {
        let base = startParams(folder: FileManager.default.homeDirectoryForCurrentUser, model: model)
        return (base.objectValue ?? [:]).merging([
            "isolatedDynamicTools": true, "environments": [], "sandbox": "read-only", "approvalPolicy": "never",
            "baseInstructions": .string(titleInstructions), "developerInstructions": .string(titleInstructions),
        ]) { $1 }
    }

    private static func reply(to message: String, model: String?, effort: String?,
                              through connection: CodexConnection) async throws -> String? {
        let answer = try await connection.request("thread/start", .object(titleParams(model: model)))
        guard let threadID = answer["thread"]?["id"]?.stringValue else {
            throw CodexError.rejected(code: 0, message: "the answer names no thread")
        }
        // See docs/notes/implementation-notes.md#codex-engine
        guard answer["isolatedDynamicTools"]?.boolValue == true else {
            throw CodexError.rejected(code: 0, message: "the title's thread would have tools")
        }
        var turn: [String: JSONValue] = [
            "threadId": .string(threadID),
            "input": [["type": "text", "text": .string(String(message.prefix(messageLength)))]],
            "outputSchema": titleSchema,
        ]
        turn["effort"] = effort.map(JSONValue.string)
        _ = try await connection.request("turn/start", .object(turn))
        return try await finishedReply(of: threadID, in: connection).flatMap(titleField)
    }

    /// A request from the server is refused, so that nothing in the thread waits for the user.
    static func finishedReply(of threadID: String, in connection: CodexConnection) async throws -> String? {
        var reply: String?
        for await item in connection.incoming {
            if case .serverRequest(let id, let method, _) = item {
                try? await connection.respondError(to: id, code: -32601, message: "Shuttle does not handle \(method) here.")
                continue
            }
            guard case .notification(let method, let params) = item,
                  params["threadId"]?.stringValue == threadID else { continue }
            if method == "item/completed", params["item"]?["type"]?.stringValue == "agentMessage" {
                reply = params["item"]?["text"]?.stringValue
            }
            guard method == "turn/completed" else { continue }
            guard params["turn"]?["status"]?.stringValue == "completed" else {
                throw CodexError.rejected(code: 0, message: "the reply was not finished")
            }
            return reply
        }
        throw CodexError.closed
    }

    private static func titleField(of reply: String) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8)))?["title"]?.stringValue
    }

    static func titleModel(among models: [ModelOption]) -> (model: String?, effort: String?) {
        let newest = CodexCatalog.newestPerFamily(models.map(\.id))
        let small = models.first {
            newest.contains($0.id) && CodexCatalog.familyAndVersion($0.id).family == titleFamily
        }
        guard let model = small ?? models.first(where: \.isRecommended) else { return (nil, nil) }
        return (model.id, model.effortLevels.contains("low") ? "low" : nil)
    }

    static func cleaned(_ reply: String) -> String? {
        var title = reply.split(whereSeparator: \.isNewline).lazy.map(trimmed).first { !$0.isEmpty } ?? ""
        while let inner = unwrapped(title) { title = inner }
        title = trimmed(title.prefix(titleLength))
        return title.isEmpty ? nil : title
    }

    /// `title` without one final period or pair of quotes around it; nil when it has neither.
    private static func unwrapped(_ title: String) -> String? {
        if title.last == "." || title.last == "。" { return trimmed(title.dropLast()) }
        guard title.count > 1, let open = title.first, let close = quotes[open], title.last == close else { return nil }
        let inner = title.dropFirst().dropLast()
        return inner.contains(open) || inner.contains(close) ? nil : trimmed(inner)
    }

    private static func trimmed(_ text: some StringProtocol) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
