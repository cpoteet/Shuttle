import Foundation
import Testing
@testable import ShuttleCore

@Suite struct StreamCoalescerTests {
    private let call = ToolCall(id: "c1", name: "Bash", kind: .command, summary: "ls")

    @Test func holdsAndReplacesText() {
        var coalescer = StreamCoalescer()
        #expect(coalescer.add(.assistantText(messageID: "a", text: "1")).isEmpty)
        #expect(coalescer.add(.assistantText(messageID: "a", text: "12")).isEmpty)
        #expect(coalescer.add(.assistantText(messageID: "a", text: "123")).isEmpty)
        #expect(coalescer.hasPending)
        #expect(coalescer.flush() == [.assistantText(messageID: "a", text: "123")])
        #expect(!coalescer.hasPending)
        #expect(coalescer.flush().isEmpty)
    }

    @Test func otherEventFlushesInOrder() {
        var coalescer = StreamCoalescer()
        #expect(coalescer.add(.assistantText(messageID: "a", text: "A1")).isEmpty)
        #expect(coalescer.add(.thinking(id: "b", text: "B", durationMs: nil)).isEmpty)
        #expect(coalescer.add(.assistantText(messageID: "a", text: "A2")).isEmpty)
        #expect(coalescer.add(.toolCall(call)) == [
            .assistantText(messageID: "a", text: "A2"),
            .thinking(id: "b", text: "B", durationMs: nil),
            .toolCall(call),
        ])
        #expect(!coalescer.hasPending)
    }

    @Test func textAndThinkingWithOneIDAreSeparateRows() {
        var coalescer = StreamCoalescer()
        _ = coalescer.add(.thinking(id: "x", text: "T", durationMs: nil))
        _ = coalescer.add(.assistantText(messageID: "x", text: "A"))
        #expect(coalescer.flush() == [.thinking(id: "x", text: "T", durationMs: nil),
                                      .assistantText(messageID: "x", text: "A")])
    }

    @Test func endedFlushesFirst() {
        var coalescer = StreamCoalescer()
        _ = coalescer.add(.assistantText(messageID: "a", text: "tail"))
        #expect(coalescer.add(.ended(exitCode: 0)) == [.assistantText(messageID: "a", text: "tail"), .ended(exitCode: 0)])
    }

    @Test func nothingHeldPassesThrough() {
        var coalescer = StreamCoalescer()
        #expect(coalescer.add(.toolCall(call)) == [.toolCall(call)])
        #expect(!coalescer.hasPending)
    }
}
