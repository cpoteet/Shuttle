import Foundation
import Testing
@testable import ClaudeEngine

@Suite struct NDJSONLineBufferTests {
    @Test func splitAndHugeLinesDecodeOnce() throws {
        var buffer = NDJSONLineBuffer()
        let small = Data(#"{"type":"system","subtype":"init"}"#.utf8)
        var lines: [Data] = []
        // One line in three chunks, the newline arriving last.
        lines += buffer.append(small[0..<10])
        lines += buffer.append(small[10..<25])
        #expect(lines.isEmpty)
        lines += buffer.append(small[25...] + Data("\n".utf8))

        // A 2 MB line in 64 KB chunks. The bytes depend on position (printable, no CR or LF, with
        // a prime period that does not divide the chunk size), so a reordered, dropped or
        // repeated chunk changes the result.
        let huge = Data((0..<(2 * 1024 * 1024)).map { UInt8(0x21 + $0 % 89) })
        let framed = huge + Data("\n".utf8)
        var offset = 0
        while offset < framed.count {
            let end = min(offset + 64 * 1024, framed.count)
            lines += buffer.append(framed[offset..<end])
            offset = end
        }
        #expect(lines.count == 2)
        #expect(lines[0] == small)
        #expect(lines[1].count == huge.count)
        #expect(lines[1] == huge)
        #expect(buffer.finish() == nil)
    }

    @Test func emptyLinesIgnored() {
        var buffer = NDJSONLineBuffer()
        let lines = buffer.append(Data("\n\r\n{\"a\":1}\n\n{\"b\":2}\r\n".utf8))
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#, #"{"b":2}"#])
    }

    @Test func finishReturnsTrailingPartial() {
        var buffer = NDJSONLineBuffer()
        #expect(buffer.append(Data("{\"a\":1}\n{\"b\"".utf8)).count == 1)
        #expect(buffer.finish().map { String(decoding: $0, as: UTF8.self) } == #"{"b""#)
        #expect(buffer.finish() == nil)
    }

    @Test func newlineAloneInItsOwnChunk() {
        var buffer = NDJSONLineBuffer()
        #expect(buffer.append(Data("\n".utf8)).isEmpty)
        #expect(buffer.append(Data(#"{"a":1}"#.utf8)).isEmpty)
        #expect(buffer.append(Data("\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#])
        #expect(buffer.append(Data("\n".utf8)).isEmpty)
        #expect(buffer.finish() == nil)
    }

    @Test func carriageReturnAndNewlineSplitAcrossChunks() {
        var buffer = NDJSONLineBuffer()
        #expect(buffer.append(Data("{\"a\":1}\r".utf8)).isEmpty)
        #expect(buffer.append(Data("\n{\"b\":2}".utf8)).map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#])
        #expect(buffer.append(Data("\r".utf8)).isEmpty)
        #expect(buffer.append(Data("\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == [#"{"b":2}"#])
        #expect(buffer.finish() == nil)
    }
}
