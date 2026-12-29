import AppKit
import CryptoKit
import ImageIO
import ShuttleCore
import SwiftUI
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#tool-servers
/// The servers' pictures, kept as small files so a list shows them at once.
@MainActor @Observable
final class ToolServerIcons {
    typealias Fetch = @Sendable (ToolServerIcon) async -> Data?

    private static let lifetime: TimeInterval = 30 * 24 * 3600
    private static var made: [URL: ToolServerIcons] = [:]

    private let folder: URL
    private let fetch: Fetch
    private var images: [String: NSImage] = [:]
    /// One for each server in this run, whatever comes of it.
    @ObservationIgnored private var loads: [String: Task<Void, Never>] = [:]

    init(folder: URL, fetch: @escaping Fetch = { icon in await SiteIcon.fetch(icon) { smallPicture(in: $0) != nil } }) {
        self.folder = folder
        self.fetch = fetch
    }

    static func of(_ workspace: Workspace) -> ToolServerIcons {
        let folder = workspace.toolServerIconFolder
        if let known = made[folder] { return known }
        let icons = ToolServerIcons(folder: folder)
        made[folder] = icons
        return icons
    }

    func image(of server: ToolServer) -> NSImage? { images[server.id] }

    /// Goes on when the caller, a row that may be gone soon, is cancelled.
    func load(_ server: ToolServer) async {
        if let load = loads[server.id] { return await load.value }
        guard let icon = server.icon else {
            if images[server.id] == nil { images[server.id] = NSImage(contentsOf: file(for: server.id)) }
            return
        }
        let load = Task { await load(icon, for: server.id) }
        loads[server.id] = load
        await load.value
    }

    private func load(_ icon: ToolServerIcon, for id: String) async {
        let file = file(for: id)
        let savedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if images[id] == nil, savedAt != nil { images[id] = NSImage(contentsOf: file) }
        if images[id] != nil, let savedAt, Date.now.timeIntervalSince(savedAt) < Self.lifetime { return }
        guard let data = await picture(icon), let image = NSImage(data: data) else { return }
        images[id] = image
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private func picture(_ icon: ToolServerIcon) async -> Data? {
        if case .app(let path) = icon {
            return FileManager.default.fileExists(atPath: path) ? Self.small(NSWorkspace.shared.icon(forFile: path)) : nil
        }
        guard let data = await fetch(icon) else { return nil }
        return await Task.detached { smallPicture(in: data) }.value
    }

    /// A hash, since an id can hold any character.
    private func file(for id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".png")
    }

    private static func small(_ image: NSImage) -> Data? {
        let side = iconPixels
        guard image.isValid, image.size.width > 0, image.size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        let scale = CGFloat(side) / max(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                              width: size.width, height: size.height))
        return bitmap.representation(using: .png, properties: [:])
    }
}

private nonisolated let iconPixels = 64
private nonisolated let pixelLimit = 40_000_000

/// The largest picture in `data` as a small PNG, without unpacking one of absurd size.
private nonisolated func smallPicture(in data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let sizes = (0..<min(CGImageSourceGetCount(source), 20)).compactMap { index -> (index: Int, pixels: Int)? in
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
              let height = properties?[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0,
              width <= pixelLimit / height else { return nil }
        return (index, width * height)
    }
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: iconPixels,
                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
    let output = NSMutableData()
    guard let largest = sizes.max(by: { $0.pixels < $1.pixels }),
          let image = CGImageSourceCreateThumbnailAtIndex(source, largest.index, options),
          let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
}

struct ToolServerIconView: View {
    let server: ToolServer
    let icons: ToolServerIcons
    let side: CGFloat

    var body: some View {
        ZStack {
            if let image = icons.image(of: server) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Rectangle().fill(ActivityPalette.menuPressed)
                Image(systemName: "powerplug.fill")
                    .font(.symbol(side * 0.5))
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
        .accessibilityHidden(true)
        .task(id: server.icon == nil) { await icons.load(server) }
    }
}
