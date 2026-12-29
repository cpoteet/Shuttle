// See README.md#icons.

import Foundation
import SwiftUI

typealias Look = (id: String, name: String, size: CGFloat, weight: Font.Weight, isCutout: Bool)
let looks: [Look] = [
    ("plus", "plus", 13, .regular, false),
    ("search", "magnifyingglass", 13, .medium, false),
    ("searchField", "magnifyingglass", 15, .medium, false),
    ("sidebar", "sidebar.left", 15, .regular, false),
    ("chat", "bubble.left.and.bubble.right", 13, .regular, false),
    ("activity", "sidebar.right", 13, .regular, false),
    ("shield", "shield", 12.5, .regular, false),
    ("question", "questionmark.circle", 12, .regular, false),
    ("finished", "checkmark.circle", 12, .regular, false),
    ("done", "checkmark.circle.fill", 12, .regular, true),
    ("folder", "folder", 12, .regular, false),
    ("doc", "doc", 12, .regular, false),
    ("read", "doc.text", 12, .medium, false),
    ("edit", "pencil", 12, .medium, false),
    ("command", "terminal", 12, .medium, false),
    ("find", "magnifyingglass", 12, .medium, false),
    ("cardEdit", "pencil", 15, .medium, false),
    ("cardQuestion", "questionmark.circle", 15, .medium, false),
    ("right", "chevron.right", 9, .semibold, false),
    ("down", "chevron.down", 8, .semibold, false),
    ("note", "chevron.down", 10, .semibold, false),
    ("back", "chevron.left", 11, .medium, false),
    ("close", "xmark", 11, .medium, false),
    ("send", "arrow.up", 13, .semibold, false),
    ("tick", "checkmark", 11, .semibold, false),
    ("run", "play", 11.5, .regular, false),
    ("running", "circle.dotted", 11.5, .regular, false),
    ("output", "text.alignleft", 11.5, .regular, false),
    ("copyCode", "doc.on.doc", 11.5, .regular, false),
    ("codeCopied", "checkmark", 11.5, .regular, false),
    // The site's own buttons
    ("copy", "doc.on.doc", 14, .medium, false),
    ("copied", "checkmark", 14, .semibold, false),
    ("notCopied", "xmark", 14, .semibold, false),
    ("tryOpen", "circle.dashed", 20, .medium, false),
    ("tryDone", "checkmark.circle.fill", 20, .medium, true),
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("export-symbols: \(message)\n".utf8))
    exit(1)
}

let work = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-symbols-\(getpid())")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
let red = "rgb(100%, 0%, 0%)"

@MainActor func svg(of look: Look) -> String {
    guard NSImage(systemSymbolName: look.name, accessibilityDescription: nil) != nil else { fail("no symbol \(look.name)") }
    let image = Image(systemName: look.name).font(.system(size: look.size, weight: look.weight))
    let view = look.isCutout
        ? AnyView(image.symbolRenderingMode(.palette).foregroundStyle(Color(red: 1, green: 0, blue: 0), Color(red: 0, green: 0, blue: 1)))
        : AnyView(image.symbolRenderingMode(.monochrome).foregroundStyle(Color(red: 0, green: 0, blue: 0)))
    let pdf = work.appendingPathComponent(look.id + ".pdf"), out = work.appendingPathComponent(look.id + ".svg")
    ImageRenderer(content: view).render { size, draw in
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(pdf as CFURL, mediaBox: &box, nil) else { fail("cannot write \(pdf.path)") }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/pdftocairo")
    task.arguments = ["-svg", pdf.path, out.path]
    do { try task.run() } catch { fail("pdftocairo: \(error)") }
    task.waitUntilExit()
    guard let text = try? String(contentsOf: out, encoding: .utf8) else { fail("no svg for \(look.name)") }
    return text
}

func matches(_ pattern: String, in text: String) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
        (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}

/// Paths drawn straight onto the page, outside <defs>, as (whole tag, d).
func drawnPaths(_ svg: String) -> [(tag: String, d: String)] {
    let body = svg.components(separatedBy: "</defs>").last ?? svg
    return matches(#"\n(<path [^>]*?\bd="([^"]+)"[^>]*/>)"#, in: body).map { ($0[1], $0[2]) }
}

func number(_ value: Double) -> String {
    let s = String(format: "%.2f", value)
    return s.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
}

/// pdftocairo's path data (absolute M, L, C and Z only) as a CGPath.
func cgPath(_ d: String) -> CGPath {
    let path = CGMutablePath()
    var tokens = d.split(separator: " ").makeIterator()
    func point() -> CGPoint {
        guard let x = tokens.next().flatMap({ Double($0) }), let y = tokens.next().flatMap({ Double($0) })
        else { fail("unreadable path data: \(d.prefix(60))") }
        return CGPoint(x: x, y: y)
    }
    while let op = tokens.next() {
        switch op {
        case "M": path.move(to: point())
        case "L": path.addLine(to: point())
        case "C": let c1 = point(), c2 = point(); path.addCurve(to: point(), control1: c1, control2: c2)
        case "Z": path.closeSubpath()
        default: fail("path command \(op) in pdftocairo output")
        }
    }
    return path
}

/// A CGPath as SVG path data.
func svgPathData(_ path: CGPath) -> String {
    var parts: [String] = []
    func p(_ pt: CGPoint) -> String { "\(number(pt.x)) \(number(pt.y))" }
    path.applyWithBlock { element in
        let pts = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: parts.append("M \(p(pts[0]))")
        case .addLineToPoint: parts.append("L \(p(pts[0]))")
        case .addQuadCurveToPoint: parts.append("Q \(p(pts[0])) \(p(pts[1]))")
        case .addCurveToPoint: parts.append("C \(p(pts[0])) \(p(pts[1])) \(p(pts[2]))")
        case .closeSubpath: parts.append("Z")
        @unknown default: fail("unknown CGPath element")
        }
    }
    return parts.joined(separator: " ")
}

/// `base` with `cut` removed, as geometry, since WebKit blurs an SVG <mask>.
func cutOut(_ cut: CGPath, from base: CGPath) -> String {
    svgPathData(base.subtracting(cut, using: .winding))
}

/// The path's outer edge, without its holes.
func outline(_ d: String) -> CGPath {
    let parts = d.components(separatedBy: "M ").filter { !$0.isEmpty }.map { cgPath("M " + $0.trimmingCharacters(in: .whitespaces)) }
    return parts.max { $0.boundingBoxOfPath.width < $1.boundingBoxOfPath.width } ?? cgPath(d)
}

/// The icon as plain paths. What lies behind another shape is cut away here, as geometry.
func paths(of look: Look, in svg: String) -> [String] {
    let shapes = drawnPaths(svg)
    if look.isCutout {
        let glyph = shapes.filter { $0.tag.contains(red) }.map(\.d), base = shapes.filter { !$0.tag.contains(red) }.map(\.d)
        guard !glyph.isEmpty, !base.isEmpty else { fail("\(look.name) has no glyph to cut out") }
        return [cutOut(cgPath(glyph.joined(separator: " ")), from: cgPath(base.joined(separator: " ")))]
    }
    guard svg.contains("<image") else { return shapes.map { svgPathData(cgPath($0.d)) } }
    let clips = matches(#"<clipPath id="clip-\d+">\s*<path [^>]*?\bd="([^"]+)""#, in: svg).map { $0[1] }
    guard clips.count == 2, let front = shapes.first else { fail("\(look.name) has a bitmap this script can't rebuild") }
    let edge = outline(front.d)
    // macOS leaves a gap around a slash and none around the other shapes here.
    let cut = !look.name.hasSuffix(".slash") ? edge
        : edge.copy(strokingWithWidth: look.size / 9, lineCap: .butt, lineJoin: .round, miterLimit: 10).union(edge, using: .winding)
    return [cutOut(cut, from: cgPath(clips[1]))] + shapes.map { svgPathData(cgPath($0.d)) }
}

var lines: [String] = []
for look in looks {
    let text = MainActor.assumeIsolated { svg(of: look) }
    guard let box = matches(#"viewBox="0 0 ([\d.]+) ([\d.]+)""#, in: text).first else { fail("no size for \(look.name)") }
    let drawn = paths(of: look, in: text)
    if drawn.isEmpty { fail("\(look.name) has no path") }
    lines.append("    \(look.id): [\(box[1]), \(box[2]), '\(drawn.map { "<path d=\"\($0)\"/>" }.joined())'],")
}
try? FileManager.default.removeItem(at: work)

let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("assets/js/symbols.js")
let script = """
// Written by scripts/export-symbols.swift; don't edit. Apple's SF Symbols; see README.md#icons.
(() => {
  const symbols = {
\(lines.joined(separator: "\n"))
  };
  window.Shuttle.symbol = (id) => {
    const [width, height, paths] = symbols[id];
    return `<svg class="symbol" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}" fill="currentColor" aria-hidden="true">${paths}</svg>`;
  };
})();

"""
try script.write(to: file, atomically: true, encoding: .utf8)
print("\(looks.count) symbols, \(script.utf8.count / 1024) KB")
