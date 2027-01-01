import Foundation
import Testing
@testable import ShuttleCore

@Suite struct CLIProbeTests {
    private func shell(_ script: String) -> CLICommand {
        CLICommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                   environment: ["PATH": "/usr/bin:/bin"])
    }

    @Test func givesTheStatusAndTheOutput() async {
        let answer = await CLIProbe.run(shell("printf out; printf err >&2; exit 3"))
        #expect(answer == CLIProbe.Answer(status: 3, output: Data("out".utf8)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandOverItsLimitIsKilledWithWhatItStarted() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let start = ContinuousClock.now
        let answer = await CLIProbe.run(shell("sleep 30 & echo $$ $! > '\(file.path)'; wait"), limit: .milliseconds(500))
        #expect(answer == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
        let pids = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        #expect(pids.count == 2)
        for pid in pids { #expect(await isGone(pid), "\(pid)") }
    }

    @Test(.timeLimit(.minutes(1)))
    func whatItLeavesRunningDoesNotHoldItUp() async {
        let start = ContinuousClock.now
        let answer = await CLIProbe.run(shell("sleep 30 & printf x"))
        #expect(answer?.output == Data("x".utf8))
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func moreThanAPipeHoldsArrivesWhole() async {
        let answer = await CLIProbe.run(shell("head -c 200000 /dev/zero"))
        #expect(answer?.output.count == 200_000)
    }

    @Test func aMissingFileIsNoAnswer() async {
        let missing = CLICommand(executable: URL(fileURLWithPath: "/nonexistent"), arguments: [], environment: [:])
        #expect(await CLIProbe.run(missing) == nil)
    }

    private func isGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
