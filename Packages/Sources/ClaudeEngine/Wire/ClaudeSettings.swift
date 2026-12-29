import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#starting-from-the-users-settings
enum ClaudeSettings {
    static let requestIDPrefix = "shuttle-settings-"

    struct Applied: Equatable {
        var model: String?
        var effort: String?
        var fastMode: Bool?
    }

    static func requestLine(id: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "get_settings"])
    }

    static func applied(from payload: JSONValue?) -> Applied {
        Applied(model: payload?["applied"]?["model"]?.stringValue,
                effort: payload?["applied"]?["effort"]?.stringValue,
                fastMode: payload?["effective"]?["fastMode"]?.boolValue)
    }

    static func turnsConnectorsOff(_ payload: JSONValue?) -> Bool {
        payload?["effective"]?[ClaudeConnectorSetting.key]?.boolValue == true
    }
}

/// The `get_settings` keys Shuttle reads: `applied.model`, `applied.effort`, and of `effective` two switches.
struct NarrowSettingsReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var object: [String: JSONValue] = [:]
        if let applied = try? container.nestedContainer(keyedBy: AppliedKeys.self, forKey: .applied) {
            var kept: [String: JSONValue] = [:]
            for key in [AppliedKeys.model, .effort] {
                if let text = applied.lenient(String.self, forKey: key) { kept[key.rawValue] = .string(text) }
            }
            object["applied"] = .object(kept)
        }
        if let effective = try? container.nestedContainer(keyedBy: EffectiveKeys.self, forKey: .effective) {
            let kept = EffectiveKeys.allCases.reduce(into: [String: JSONValue]()) { kept, key in
                kept[key.rawValue] = effective.lenient(Bool.self, forKey: key).map(JSONValue.bool)
            }
            if !kept.isEmpty { object["effective"] = .object(kept) }
        }
        value = .object(object)
    }

    enum CodingKeys: String, CodingKey { case applied, effective }
    enum AppliedKeys: String, CodingKey { case model, effort }
    enum EffectiveKeys: String, CodingKey, CaseIterable { case fastMode, disableClaudeAiConnectors }
}
