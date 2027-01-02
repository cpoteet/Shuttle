import Foundation
import ShuttleCore

/// A tool server's question with what Codex adds to it. See docs/notes/implementation-notes.md#codex-app-access
struct CodexElicitation: Equatable, Sendable {
    private let question: ServerQuestion
    private let meta: JSONValue

    /// nil for what Shuttle can't show, such as a confirmation with this device.
    init?(_ params: JSONValue) {
        let mode = params["mode"]?.stringValue
        guard let question = ServerQuestion(
            message: params["message"]?.stringValue, server: params["serverName"]?.stringValue,
            mode: mode?.lowercased().hasSuffix("form") == true ? "form" : mode, schema: params["requestedSchema"],
            link: params["url"]?.stringValue) else { return nil }
        self.question = question
        meta = params["_meta"] ?? .null
    }

    var isForm: Bool { question.isForm }
    var link: URL? { question.link }

    var card: ApprovalRequest.Kind {
        guard question.isApproval else { return question.card }
        let subtitle = meta["subtitle"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let input = app == nil ? inputLines : ""
        return .tool(name: question.message, summary: input.isEmpty ? question.message : input,
                     detail: [question.asker, subtitle].compactMap { $0 }.joined(separator: "\n"),
                     sessionRule: sessionRule, switchMode: nil)
    }

    func answer(_ decision: ApprovalDecision) -> JSONValue {
        var answer = question.answer(decision)
        if decision == .allowForSession, question.isApproval { answer["_meta"] = ["persist": "session"] }
        return .object(answer)
    }

    // MARK: - Approvals

    /// The bundle id of the app that computer use asks for.
    var appID: String? {
        guard question.isApproval, meta["connector_id"] == "computer-use" else { return nil }
        return meta["tool_params"]?["app"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    var isLowRisk: Bool { meta["riskLevel"] == "low" }

    var offersSession: Bool {
        meta["persist"] == "session" || meta["persist"]?.arrayValue?.contains("session") == true
    }

    private var app: String? {
        guard meta["connector_id"] == "computer-use" else { return nil }
        return shownParameters.first { $0["name"] == "app" }?["value"]?.stringValue
    }

    private var sessionRule: String? {
        guard offersSession else { return nil }
        if let app { return "everything in \(app)" }
        return meta["tool_name"]?.stringValue.map { "every \($0) call" }
    }

    private var shownParameters: [JSONValue] { meta["tool_params_display"]?.arrayValue ?? [] }

    private var inputLines: String {
        let shown = shownParameters.compactMap { parameter in
            (parameter["display_name"] ?? parameter["name"])?.stringValue.map { ($0, parameter["value"] ?? .null) }
        }
        let all = shown.isEmpty ? (meta["tool_params"]?.objectValue ?? [:]).sorted { $0.key < $1.key } : shown
        return all.map { "\($0.0): \(ServerQuestion.text($0.1))" }.joined(separator: "\n")
    }
}
