import Foundation
import ShuttleCore
@testable import ClaudeEngine

/// Short, invented lines in the shapes the CLI and the desktop app write.
enum PeerLines {
    static let socket = "uds:/tmp/cc-socks/11951.sock"
    static let desktopParent = "local_11111111-2222-3333-4444-555555555555"
    static let desktopChild = "local_66666666-7777-8888-9999-000000000000"
    static let parentID = "aaaaaaaa-0000-0000-0000-000000000001"
    static let childID = "aaaaaaaa-0000-0000-0000-000000000002"
    static let time = "2026-01-05T10:00:00.000Z"
    static let date = WireTimestamp.parse(time)

    static let lookup: ClaudePeers.LocalLookup = { id in
        switch id {
        case desktopParent: (id: parentID, title: "Plan the garden")
        case desktopChild: (id: childID, title: "Draw the beds")
        default: nil
        }
    }

    static func wrapped(_ body: String, from: String, name: String) -> String {
        "<cross-session-message from=\"\(from)\" from-name=\"\(name)\">\n\(body)\n</cross-session-message>"
    }

    static func message(_ body: String, from: String, name: String) -> String {
        "Another Claude session sent a message:\n" + wrapped(body, from: from, name: name)
            + "\n\nThis came from another Claude session, not typed by your user."
    }

    static func user(_ text: String, uuid: String = UUID().uuidString.lowercased(), _ extra: [String: Any] = [:])
        -> [String: Any] {
        ["type": "user", "uuid": uuid, "timestamp": time, "message": ["role": "user", "content": text]]
            .merging(extra) { $1 }
    }

    static func peer(_ body: String, from: String, name: String, uuid: String = UUID().uuidString.lowercased(),
                     origin: [String: Any] = [:], _ extra: [String: Any]) -> [String: Any] {
        let origin = ["kind": "peer", "from": from, "name": name, "body": body].merging(origin) { $1 }
        return user(message(body, from: from, name: name), uuid: uuid, ["origin": origin].merging(extra) { $1 })
    }

    static func live(_ body: String, from: String = socket, name: String = "probe-parent") -> [String: Any] {
        peer(body, from: from, name: name,
             origin: ["verifiedPeerPid": 11951, "msg_id": "m-1", "fromMode": "prompting", "verifiedLocal": true],
             ["isReplay": true, "isSynthetic": true, "parent_tool_use_id": NSNull()])
    }

    static func saved(_ body: String, from: String = desktopParent, name: String = "Plan the garden",
                      origin: [String: Any] = [:]) -> [String: Any] {
        peer(body, from: from, name: name, uuid: "bbbbbbbb-0000-0000-0000-00000000000A", origin: origin,
             ["isMeta": true, "turnOrigin": "peer"])
    }

    static func call(_ name: String, _ input: [String: Any], id: String = "toolu_1") -> [String: Any] {
        ["type": "assistant", "uuid": UUID().uuidString, "timestamp": time,
         "message": ["id": "msg_\(id)", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
    }

    static func result(_ text: String, id: String = "toolu_1", isError: Bool = false) -> [String: Any] {
        ["type": "user", "uuid": UUID().uuidString, "timestamp": time,
         "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": isError,
                                                  "content": [["type": "text", "text": text]]]]]]
    }

    static func answer(_ fields: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }

    static func reply(_ text: String) -> [String: Any] {
        ["type": "assistant", "uuid": UUID().uuidString, "timestamp": time,
         "message": ["id": "msg_\(UUID())", "content": [["type": "text", "text": text]]]]
    }

    static func data(_ objects: [[String: Any]]) throws -> Data {
        var data = Data()
        for object in objects {
            data += try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
        }
        return data
    }

    static func lines(_ events: [EngineEvent]) -> [SessionLine] {
        events.compactMap { if case .sessionLine(let line) = $0 { line } else { nil } }
    }

    static func lines(_ entries: [HistoryEntry]) -> [SessionLine] {
        lines(entries.compactMap { if case .event(let event) = $0 { event } else { nil } })
    }
}
