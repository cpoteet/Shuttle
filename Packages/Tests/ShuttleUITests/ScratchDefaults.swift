import Foundation
import Testing

// See docs/notes/implementation-notes.md#settings
struct ScratchDefaults {
    let defaults: UserDefaults
    private let folder: URL
    private let suite: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        suite = folder.appendingPathComponent("defaults").path
        defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}
