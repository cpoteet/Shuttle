import Foundation
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct MotionTests {
    @Test func movesStopWithReduceMotionAndFadesStay() {
        for motion in [Motion.quick, .swap, .move, .send] {
            #expect(motion.move(reduceMotion: true) == nil)
            #expect(motion.move(reduceMotion: false) == motion.curve)
            #expect(motion.fade() == motion.curve)
        }
        #expect(Motion.move.curve == .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32))
        #expect([Motion.quick, .swap, .send].map(\.rawValue) == [0.15, 0.2, 0.42])
    }

    @Test func layersMoveByTheSameCurve() {
        var points = [Float](repeating: 0, count: 4)
        points.withUnsafeMutableBufferPointer { buffer in
            CAMediaTimingFunction.shuttle.getControlPoint(at: 1, values: buffer.baseAddress!)
            CAMediaTimingFunction.shuttle.getControlPoint(at: 2, values: buffer.baseAddress! + 2)
        }
        #expect(points == [0.2, 0.8, 0.2, 1])
    }

    @Test func timingsComeFromMotion() throws {
        let allowed: Set = [
            "StatusArea.swift: .easeOut(duration: 0.9)", // the light on a row that just changed
            "ActivityPanel.swift: .easeOut(duration: 0.4)", // the highlight on a task that was looked up
        ]
        let ownTiming = /duration: ?[0-9.]+|withAnimation ?\{|\.(default|linear|easeIn|easeOut|easeInOut|spring|smooth|snappy|bouncy|interactiveSpring|interpolatingSpring|timingCurve)\b(\([^)]*\))?/
        let package = URL(fileURLWithPath: #filePath).appending(path: "../../..").standardizedFileURL
        var found: [String] = []
        for folder in ["Sources/ShuttleUI", "../Shuttle/Views"] {
            let sources = package.appending(path: folder).standardizedFileURL
            let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            for case let file as URL in files
            where file.pathExtension == "swift" && file.lastPathComponent != "Motion.swift" {
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                where line.contains("nimation") || line.contains("transition") || line.contains("duration:") {
                    found += line.matches(of: ownTiming).map { "\(file.lastPathComponent): \($0.output.0)" }
                }
            }
        }
        #expect(Set(found).subtracting(allowed).isEmpty, "\(found)")
    }
}
