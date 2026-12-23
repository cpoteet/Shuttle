import Foundation
import ShuttleCore

/// What a request for more permissions covers, in words.
enum CodexPermissions {
    /// nil when it asks for nothing Shuttle can name.
    static func summary(_ requested: JSONValue) -> String? {
        var parts: [String] = []
        if requested["network"]?["enabled"]?.boolValue == true { parts.append("Network access") }
        let fileSystem = requested["fileSystem"]
        for (key, label) in [("read", "Read"), ("write", "Write")] {
            let paths = fileSystem?[key]?.arrayValue?.compactMap(\.stringValue) ?? []
            if !paths.isEmpty { parts.append("\(label) \(paths.joined(separator: ", "))") }
        }
        for entry in fileSystem?["entries"]?.arrayValue ?? [] {
            guard let access = entry["access"]?.stringValue else { continue }
            parts.append("\(access.prefix(1).uppercased() + access.dropFirst()) \(target(entry["path"] ?? .null))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// Whatever isn't known to only read or connect counts as writing.
    static func includesWriting(_ requested: JSONValue) -> Bool {
        func others(_ value: JSONValue?, besides known: Set<String>) -> Bool {
            (value?.objectValue ?? [:]).contains { !known.contains($0.key) && !$0.value.isNull && $0.value != [] }
        }
        let fileSystem = requested["fileSystem"]
        return others(requested, besides: ["network", "fileSystem"])
            || others(fileSystem, besides: ["read", "entries", "globScanMaxDepth"])
            || (fileSystem?["entries"]?.arrayValue ?? []).contains { $0["access"] != "read" && $0["access"] != "deny" }
    }

    private static func target(_ path: JSONValue) -> String {
        if let named = path["path"]?.stringValue ?? path["pattern"]?.stringValue { return named }
        let special = path["value"]
        let place = switch special?["kind"]?.stringValue {
        case "root": "anywhere on this Mac"
        case "project_roots": "in the session’s folders"
        case "tmpdir", "slash_tmp": "in temporary folders"
        case "minimal": "the system files commands need"
        case "unknown": special?["path"]?.stringValue ?? "a place Shuttle doesn’t know"
        default: "a place Shuttle doesn’t know"
        }
        return special?["subpath"]?.stringValue.map { "\(place), under \($0)" } ?? place
    }
}
