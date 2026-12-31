import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct ThreadMarkTests {
    @Test(arguments: FolderThread.allCases)
    func theMenusMarkFollowsLightAndDark(_ thread: FolderThread) throws {
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            let appearance = try #require(NSAppearance(named: name))
            let expected = try #require(resolved(thread, in: appearance))
            let drawn = try #require(pixel(of: ThreadMark.image(thread), in: appearance))
            #expect(zip(drawn, expected).allSatisfy { abs(Int($0) - $1) <= 2 }, "\(drawn) is not \(expected)")
        }
    }

    private func resolved(_ thread: FolderThread, in appearance: NSAppearance) -> [Int]? {
        var color: CGColor?
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor(ActivityPalette.thread(thread.paletteIndex)).usingColorSpace(.sRGB)?.cgColor
        }
        return color?.components?.prefix(3).map { Int(($0 * 255).rounded()) }
    }

    /// Where the mark's lowest line is.
    private func pixel(of image: NSImage, in appearance: NSAppearance) -> [UInt8]? {
        let scale = 4
        let side = Int(image.size.width) * scale
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let data = context.data else { return nil }
        let offset = Int(11.2 * Double(scale)) * context.bytesPerRow + 5 * scale * 4
        return (0..<3).map { data.load(fromByteOffset: offset + $0, as: UInt8.self) }
    }
}
