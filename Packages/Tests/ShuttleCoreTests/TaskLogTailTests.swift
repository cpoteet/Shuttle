import Foundation
import Testing
@testable import ShuttleCore

struct TaskLogTailTests {
    private static func withFile(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("task.output"))
    }

    private static func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test func blankLinesStayWhenAskedFor() throws {
        try Self.withFile { url in
            func lines(_ text: String) -> [String]? {
                try? Data(text.utf8).write(to: url)
                return TaskLogTail.lines(of: url, maxBytes: 4_096, count: .max, keepsBlankLines: true)
            }
            #expect(lines("a\n\n  \nb\n") == ["a", "", "  ", "b"])
            #expect(lines("10%\r20%\n\n") == ["20%", ""])
            #expect(lines("") == [])
        }
    }

    @Test func lastLinesOfGrowingFile() throws {
        try Self.withFile { url in
            try Data("one\ntwo\nthree\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == ["two", "three"])

            try Self.append("four\nfi", to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == ["four", "fi"])

            try Self.append("ve\n\n", to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == ["four", "five"])
        }
    }

    @Test func missingFileIsNil() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-missing-\(UUID().uuidString)")
        #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == nil)
    }

    @Test func emptyFileHasNoLines() throws {
        try Self.withFile { url in
            try Data().write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == [])
        }
    }

    @Test func cutLineIsDropped() throws {
        try Self.withFile { url in
            try Data("a long first line\nsecond\nthird\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 16, count: 5) == ["second", "third"])
        }
    }

    @Test func cutLineIsKeptWhenNothingElseShows() throws {
        try Self.withFile { url in
            try Data("0123456789abcdef".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 6, count: 2) == ["abcdef"])

            try Data("0123456789abcdef\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 7, count: 2) == ["abcdef"])

            try Data("progress 10%\rprogress 50%\rprogress 100%".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 20, count: 2) == ["progress 100%"])
        }
    }

    @Test func lineStartingExactlyAtTheCutIsKept() throws {
        try Self.withFile { url in
            try Data("first\nsecond\nthird\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 13, count: 5) == ["second", "third"])
        }
    }

    @Test func carriageReturnsKeepTheLastRedraw() throws {
        try Self.withFile { url in
            try Data("10%\r50%\r100%\r\ndone\r\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2) == ["100%", "done"])
        }
    }

    @Test func cutInsideAMultibyteCharacterStillReads() throws {
        try Self.withFile { url in
            try Data("ééé\nok\n".utf8).write(to: url)
            #expect(TaskLogTail.lines(of: url, maxBytes: 5, count: 2) == ["ok"])
        }
    }
}
