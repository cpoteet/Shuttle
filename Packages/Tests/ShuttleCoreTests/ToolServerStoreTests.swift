import Foundation
import Testing
@testable import ShuttleCore

@Suite struct ToolServerStoreTests {
    private func withStorage(_ body: (URL) throws -> Void) throws {
        let storage = FileManager.default.temporaryDirectory.appending(path: "ShuttleServerStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        try body(storage)
    }

    @Test func aListComesBackWithoutItsStatesAndErrors() throws {
        try withStorage { storage in
            let readAt = Date(timeIntervalSince1970: 1000)
            let servers = [ToolServer.fake("a", estimatedTokens: 700, state: .failed("private words"),
                                           icon: .site("private.example.com")),
                           ToolServer.fake("b", source: .agent, startsOn: false, staysOnUnchosen: true, canSwitch: false,
                                           toolCount: nil)]
            let reading = ToolServerReading(list: ToolServerList(servers: servers, accountServersAreOff: true), readAt: readAt)
            ToolServerStore(storage: storage).save(["fake": ["/p": reading]])
            let text = try String(contentsOf: storage.appending(path: "tool-servers.json"), encoding: .utf8)
            #expect(!text.contains("private"))
            var expected = servers
            expected[0].state = .ready
            expected[0].icon = nil
            #expect(ToolServerStore(storage: storage).load()
                == ["fake": ["/p": ToolServerReading(list: ToolServerList(servers: expected, accountServersAreOff: true),
                                                     readAt: .distantPast)]])
        }
    }

    @Test func anUnreadableFileIsSetAside() throws {
        try withStorage { storage in
            let store = ToolServerStore(storage: storage)
            #expect(store.load().isEmpty)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try Data("no".utf8).write(to: store.file)
            #expect(store.load().isEmpty)
            #expect(FileManager.default.fileExists(atPath: store.file.path + ".unreadable"))
        }
    }
}
