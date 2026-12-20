import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct ThreadPerfTests {
    nonisolated private static let history: URL? = {
        guard let path = ProcessInfo.processInfo.environment["SHUTTLE_PERF_HISTORY"], path.hasSuffix(".jsonl"),
              FileManager.default.isReadableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }()

    private static let updates = 100
    private static let clock = ContinuousClock()

    @Test(.enabled(if: history != nil, "SHUTTLE_PERF_HISTORY does not name a readable .jsonl session file."))
    func streamUpdateCost() throws {
        let data = try Data(contentsOf: try #require(Self.history))
        var entries: [HistoryEntry] = []
        let read = Self.clock.measure { entries = ClaudeHistoryReader.entries(from: data) }
        let model = SessionModel()
        let load = Self.clock.measure { model.loadHistory(entries) }
        report("history \(data.count / 1_000_000) MB: entries(from:) \(ms(read)), loadHistory \(ms(load)), "
            + "\(entries.count) entries, \(model.items.count) items, \(model.turns.count) turns")

        let longest = model.items.compactMap { item -> String? in
            if case .assistant(_, let text) = item { text } else { nil }
        }.max { $0.utf8.count < $1.utf8.count }
        if let longest {
            let parses = (0..<5).map { _ in
                Self.clock.measure { _ = MarkdownContentView(text: longest, cacheResult: false) }
            }
            report("markdown parse of longest answer (\(longest.utf8.count) bytes): first \(ms(parses[0])), "
                + "median of 5 \(ms(median(parses)))")
        }

        model.recordUserMessage(UserMessage(text: "Measure the thread"))
        model.apply(.turnStarted(.user))
        var streamed = ""
        for density in [ThreadDensity.summary, .answersOnly, .full] {
            _ = ThreadRows.build(model: model, density: density)
            var times: [Duration] = []
            var rowCount = 0
            for update in 0..<Self.updates {
                streamed += "word \(update) of the streamed answer, "
                model.apply(.assistantText(messageID: "perf-stream#0", text: streamed))
                times.append(Self.clock.measure { rowCount = ThreadRows.build(model: model, density: density).count })
            }
            let sorted = times.sorted()
            report("\(density): \(model.items.count) items, \(rowCount) rows, ThreadRows.build median "
                + "\(ms(median(times))), p95 \(ms(sorted[Int((Double(sorted.count - 1) * 0.95).rounded())])), "
                + "max \(ms(sorted[sorted.count - 1]))")
            #expect(rowCount > 0)
        }
    }

    private func median(_ times: [Duration]) -> Duration {
        times.sorted()[times.count / 2]
    }

    private func ms(_ duration: Duration) -> String {
        let value = Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
        return String(format: "%.2f ms", value)
    }

    private func report(_ line: String) {
        print("[ThreadPerf] " + line)
    }
}
