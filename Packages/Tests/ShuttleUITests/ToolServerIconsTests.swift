import AppKit
import ShuttleCore
import Synchronization
import Testing
@testable import ShuttleUI

@MainActor @Suite struct ToolServerIconsTests {
    private static func picture(_ color: NSColor, side: CGFloat) -> Data? {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { color.setFill(); $0.fill(); return true }
        return image.tiffRepresentation
    }

    private static func server(_ id: String, _ icon: ToolServerIcon?) -> ToolServer {
        ToolServer(id: id, name: id, source: .user, startsOn: true, icon: icon)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ShuttleIcons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test func anIconIsFetchedOnceMadeSmallAndKept() async throws {
        try await withFolder { folder in
            let asked = Mutex(0)
            let data = Self.picture(.red, side: 300)
            let icons = ToolServerIcons(folder: folder) { _ in
                asked.withLock { $0 += 1 }
                return data
            }
            let server = Self.server("claude.ai Mail/../x", .site("example.com"))
            await icons.load(server)
            await icons.load(server)
            #expect(asked.withLock { $0 } == 1)
            #expect(icons.image(of: server)?.representations.first?.pixelsWide == 64)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(files.count == 1 && files[0].hasSuffix(".png") && !files[0].contains("Mail"))

            let later = ToolServerIcons(folder: folder) { _ in
                asked.withLock { $0 += 1 }
                return nil
            }
            let saved = Self.server(server.id, nil)
            await later.load(saved)
            #expect(later.image(of: saved) != nil, "shown before anyone knows where it came from")
            await later.load(server)
            #expect(asked.withLock { $0 } == 1, "a fresh one isn't asked for again")
        }
    }

    @Test func aFailureIsNotRepeatedInTheSameRun() async throws {
        try await withFolder { folder in
            let asked = Mutex(0)
            let icons = ToolServerIcons(folder: folder) { _ in
                asked.withLock { $0 += 1 }
                return nil
            }
            let server = Self.server("a", .site("example.com"))
            await icons.load(server)
            await icons.load(server)
            #expect(icons.image(of: server) == nil)
            #expect(asked.withLock { $0 } == 1)
        }
    }

    @Test func aClosedMenuDoesNotLoseTheIcon() async throws {
        try await withFolder { folder in
            let data = Self.picture(.red, side: 100)
            let icons = ToolServerIcons(folder: folder) { _ in
                try? await Task.sleep(for: .milliseconds(80))
                return Task.isCancelled ? nil : data
            }
            let server = Self.server("a", .site("example.com"))
            let row = Task { await icons.load(server) }
            try await Task.sleep(for: .milliseconds(20))
            row.cancel()
            await icons.load(server)
            #expect(icons.image(of: server) != nil)
        }
    }

    @Test func whatIsNoPictureIsNoIcon() async throws {
        try await withFolder { folder in
            let icons = ToolServerIcons(folder: folder) { _ in Data("<svg></svg>".utf8) }
            let server = Self.server("a", .site("example.com"))
            await icons.load(server)
            #expect(icons.image(of: server) == nil)
        }
    }

    @Test func anAppsIconComesFromTheApp() async throws {
        try await withFolder { folder in
            let icons = ToolServerIcons(folder: folder) { _ in nil }
            let there = Self.server("finder", .app(path: "/System/Library/CoreServices/Finder.app"))
            let gone = Self.server("gone", .app(path: "/Applications/No Such App.app"))
            await icons.load(there)
            await icons.load(gone)
            #expect(icons.image(of: there) != nil)
            #expect(icons.image(of: gone) == nil)
        }
    }
}
