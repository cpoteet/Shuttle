import Foundation
import Testing
@testable import ShuttleCore

final class CatalogStoreTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleCatalogStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private static let catalog = EngineCatalog(
        current: [ModelOption(id: "opus", displayName: "Opus 5.5", summary: "Complex work", resolvedID: "claude-opus-5-5",
                              effortLevels: ["low", "high"], supportsFast: true, isRecommended: true)],
        more: [ModelOption(id: "claude-opus-4-8", displayName: "Opus 4.8", summary: nil, resolvedID: nil,
                           effortLevels: [], supportsFast: false, isRecommended: false)],
        commands: [SlashCommand(name: "context", summary: "Show context", argumentHint: nil, aliases: ["ctx"],
                                isAvailable: true),
                   SlashCommand(name: "help", summary: "List", argumentHint: "[topic]", aliases: [], isAvailable: false,
                                action: .openCommandList)])

    @Test func storedCatalogRoundTrips() {
        let store = CatalogStore(storage: storage)
        #expect(store.load().isEmpty)
        var stored = StoredCatalog(models: Self.catalog)
        stored.commands["/tmp/a"] = Self.catalog.commands.map(StoredCommand.init)
        store.save(["claude": stored])
        let loaded = CatalogStore(storage: storage).load()
        #expect(loaded == ["claude": stored])
        #expect(loaded["claude"]?.models == EngineCatalog(current: Self.catalog.current, more: Self.catalog.more,
                                                          commands: []))
        #expect(loaded["claude"]?.commands["/tmp/a"]?.map(\.command) == Self.catalog.commands)
    }

    @Test func unknownActionReadsAsNone() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let json = #"{"claude":{"commands":{"/tmp/a":[{"name":"x","action":"somethingNew"},{"name":"y"}]}}}"#
        try Data(json.utf8).write(to: storage.appending(path: "catalog.json"))
        let commands = CatalogStore(storage: storage).load()["claude"]?.commands["/tmp/a"]?.map(\.command)
        #expect(commands?.map(\.name) == ["x", "y"])
        #expect(commands?.map(\.action) == [nil, nil])
    }

    @Test func unreadableCatalogIsSetAside() throws {
        let file = storage.appending(path: "catalog.json")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(CatalogStore(storage: storage).load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let setAside = storage.appending(path: "catalog.json.unreadable")
        #expect(try Data(contentsOf: setAside) == Data("not json".utf8))
    }
}
