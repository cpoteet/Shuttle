#!/usr/bin/env swift
// Usage: swift scripts/make-icon.swift [retro-dark|retro] [output folder]
import AppKit
import SwiftUI

struct Palette {
    let top: UInt32
    let bottom: UInt32
    let stripes: [UInt32]
}

struct Layout {
    let pixels: Int
    let tile: CGFloat
    let radius: CGFloat
    let band: CGFloat
    let stripes: [Int]
    let turn: CGFloat

    static func full(_ pixels: Int, tile: CGFloat) -> Layout {
        Layout(pixels: pixels, tile: tile, radius: tile * 0.125, band: tile * 0.17,
               stripes: [0, 1, 2, 3, 4], turn: tile * 0.09)
    }
}

let palettes = [
    "retro-dark": Palette(top: 0x22304A, bottom: 0x121A2B,
                          stripes: [0xEF3E4F, 0xFF7A45, 0xFFC247, 0x3DBFAE, 0xF6E7C8]),
    "retro": Palette(top: 0xFFF6E2, bottom: 0xFFE9C4,
                     stripes: [0xD7263D, 0xF46036, 0xF9B233, 0x2A9D8F, 0x1B3A57]),
]

// Small sizes use fewer stripes, fitted to whole pixels.
let layouts = [
    Layout(pixels: 16, tile: 14, radius: 2, band: 2, stripes: [0, 4], turn: 1),
    Layout(pixels: 32, tile: 28, radius: 3.5, band: 4, stripes: [0, 4], turn: 2.5),
    Layout(pixels: 64, tile: 52, radius: 6.5, band: 10, stripes: [0, 1, 2, 3, 4], turn: 5),
    .full(128, tile: 104),
    .full(256, tile: 206),
    .full(512, tile: 412),
    .full(1024, tile: 824),
]

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func sPath(offset: CGFloat, layout: Layout, center: CGFloat, size: CGFloat) -> CGPath {
    let left = center - layout.turn, right = center + layout.turn
    let upper = layout.radius - offset, lower = layout.radius + offset
    let path = CGMutablePath()
    path.move(to: CGPoint(x: size, y: center - 2 * layout.radius + offset))
    path.addLine(to: CGPoint(x: left, y: center - 2 * layout.radius + offset))
    path.addArc(center: CGPoint(x: left, y: center - layout.radius), radius: upper,
                startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
    path.addLine(to: CGPoint(x: right, y: center - offset))
    path.addArc(center: CGPoint(x: right, y: center + layout.radius), radius: lower,
                startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
    path.addLine(to: CGPoint(x: 0, y: center + 2 * layout.radius + offset))
    return path
}

func render(_ palette: Palette, _ layout: Layout) -> Data {
    let size = CGFloat(layout.pixels), center = size / 2
    let context = CGContext(data: nil, width: layout.pixels, height: layout.pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: size)
    context.scaleBy(x: 1, y: -1)

    let tile = CGRect(x: center - layout.tile / 2, y: center - layout.tile / 2, width: layout.tile, height: layout.tile)
    let shape = RoundedRectangle(cornerRadius: layout.tile * 0.225, style: .continuous).path(in: tile).cgPath

    if layout.pixels >= 64 {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.025,
                          color: color(0x000000, alpha: 0.3))
        context.addPath(shape)
        context.setFillColor(color(palette.bottom))
        context.fillPath()
        context.restoreGState()
    }

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(palette.top), color(palette.bottom)] as CFArray,
                              locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])

    let step = layout.band / CGFloat(layout.stripes.count)
    for (index, stripe) in layout.stripes.enumerated() {
        let start = -layout.band / 2 + CGFloat(index) * step
        let width = layout.band / 2 - start
        context.addPath(sPath(offset: start + width / 2, layout: layout, center: center, size: size))
        context.setStrokeColor(color(palette.stripes[stripe]))
        context.setLineWidth(width)
        context.strokePath()
    }
    context.restoreGState()

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    return bitmap.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
let name = arguments.count > 1 ? arguments[1] : "retro-dark"
guard let palette = palettes[name] else {
    print("Unknown palette \(name). Choose from: \(palettes.keys.sorted().joined(separator: ", "))")
    exit(1)
}
let output = URL(fileURLWithPath: arguments.count > 2 ? arguments[2] : "Shuttle/Assets.xcassets/AppIcon.appiconset")
for layout in layouts {
    try render(palette, layout).write(to: output.appendingPathComponent("icon_\(layout.pixels).png"))
}
print("Wrote \(layouts.count) \(name) images to \(output.path)")
