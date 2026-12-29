import Foundation

struct ToolServerReading: Equatable {
    var list: ToolServerList
    var readAt: Date
}

/// Of each server what a row needs; its state, its error and where its icon comes from are never written.
private struct StoredServer: Codable {
    var id: String
    var name: String
    var source: ToolServer.Source
    var toolCount: Int?
    var estimatedTokens: Int?
    var startsOn: Bool
    var staysOnUnchosen: Bool
    var canSwitch: Bool

    init(_ server: ToolServer) {
        id = server.id
        name = server.name
        source = server.source
        toolCount = server.toolCount
        estimatedTokens = server.estimatedTokens
        startsOn = server.startsOn
        staysOnUnchosen = server.staysOnUnchosen
        canSwitch = server.canSwitch
    }

    var server: ToolServer {
        ToolServer(id: id, name: name, source: source, toolCount: toolCount,
                   estimatedTokens: estimatedTokens, startsOn: startsOn, staysOnUnchosen: staysOnUnchosen,
                   canSwitch: canSwitch)
    }
}

private struct StoredReading: Codable {
    var servers: [StoredServer]
    var accountServersAreOff: Bool
}

// See docs/notes/implementation-notes.md#tool-servers
struct ToolServerStore {
    /// By raw engine id, then by `FolderPath.key`.
    typealias Readings = [String: [String: ToolServerReading]]

    let file: URL

    init(storage: URL) {
        file = storage.appending(path: "tool-servers.json")
    }

    /// Good to show and due to be read again, without its states and icons.
    func load() -> Readings {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        if let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: [String: StoredReading]].self, from: data) {
            return stored.mapValues { folders in
                folders.mapValues { reading in
                    ToolServerReading(list: ToolServerList(servers: reading.servers.map(\.server),
                                                           accountServersAreOff: reading.accountServersAreOff),
                                      readAt: .distantPast)
                }
            }
        }
        let setAside = file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".unreadable")
        _ = try? FileManager.default.replaceItemAt(setAside, withItemAt: file)
        return [:]
    }

    func save(_ readings: Readings) {
        let stored = readings.mapValues { folders in
            folders.mapValues { reading in
                StoredReading(servers: reading.list.servers.map(StoredServer.init),
                              accountServersAreOff: reading.list.accountServersAreOff)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(stored) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
