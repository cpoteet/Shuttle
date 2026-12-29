import Darwin
import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexConnectionTests {
    // MARK: - Requests and responses

    @Test(.timeLimit(.minutes(1)))
    func initializeSendsExperimentalCapability() async throws {
        let transport = try ReplayTransport(fixture: "codex-initialize")
        let connection = CodexConnection(transport: transport)
        try await connection.initialize(clientName: "shuttle", version: "1.2")

        let written = await transport.written
        #expect(written.count == 2)
        let first = try #require(written.first)
        #expect(first["method"] == "initialize")
        #expect(first["id"] == 1)
        #expect(first["params"]?["capabilities"]?["experimentalApi"] == true)
        let left = first["params"]?["capabilities"]?["optOutNotificationMethods"]?.arrayValue?.compactMap(\.stringValue)
        #expect(left?.contains("item/commandExecution/outputDelta") == true)
        #expect(Set(left ?? []).isDisjoint(with: CodexWireDrift.handledNotifications))
        #expect(first["params"]?["clientInfo"] == ["name": "shuttle", "title": "Shuttle", "version": "1.2"])
        #expect(written.last == ["method": "initialized"])
        await connection.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func responsesMatchByID() async throws {
        let transport = ScriptedTransport()
        let connection = CodexConnection(transport: transport)
        async let first = connection.request("first/method", ["n": 1])
        async let second = connection.request("second/method", ["n": 2])

        let requests = try #require(await transport.waitForWrites(2))
        let idOf = Dictionary(uniqueKeysWithValues: requests.map { ($0["method"]?.stringValue ?? "", $0["id"]!) })
        #expect(Set(idOf.values) == [1, 2])
        transport.send(["id": idOf["second/method"]!, "result": ["who": "second"]])
        transport.send(["id": idOf["first/method"]!, "result": ["who": "first"]])

        #expect(try await first == ["who": "first"])
        #expect(try await second == ["who": "second"])
        let lines = await transport.writtenLines.map { String(decoding: $0, as: UTF8.self) }
        #expect(lines.contains(#"{"id":1,"method":"first/method","params":{"n":1}}"#)
            || lines.contains(#"{"id":1,"method":"second/method","params":{"n":2}}"#))
        await connection.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func jsonRPCErrorThrowsRejected() async throws {
        let transport = try ReplayTransport(fixture: "codex-interrupt-command-and-text-errors")
        let connection = CodexConnection(transport: transport)
        let params: JSONValue = ["threadId": "t", "turnId": "u"]

        await #expect(throws: CodexError.rejected(
            code: -32600, message: "expected active turn id wrong-turn but found 01a2953f-2751-7363-8605-c4a8953502e7"
        )) { try await connection.request("turn/interrupt", params) }
        #expect(try await connection.request("turn/interrupt", params) == [:])
        _ = try? await connection.request("turn/interrupt", params)
        await #expect(throws: CodexError.rejected(code: -32600, message: "no active turn to interrupt")) {
            try await connection.request("turn/interrupt", params)
        }
        await connection.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func serverRequestIsDelivered() async throws {
        let lines = try FixtureReplay.load("codex-approval-command-accept")
        let transport = ReplayTransport(lines)
        let connection = CodexConnection(transport: transport)
        let log = IncomingLog(connection)
        let client = lines.filter { $0.direction == .client && $0.isRequest }
        try await connection.initialize(clientName: "shuttle", version: "1.2")
        for line in client where ["thread/start", "turn/start"].contains(line.method) {
            _ = try await connection.request(line.method!, line.params)
        }

        #expect(await log.wait { items in
            items.contains {
                if case .serverRequest(0, "item/commandExecution/requestApproval", let params) = $0 {
                    params["itemId"] != nil
                } else { false }
            }
        })
        try await connection.respond(to: 0, result: ["decision": "accept"])
        let lastLine = try #require(await transport.written.last)
        #expect(lastLine == ["id": 0, "result": ["decision": "accept"]])
        #expect(await log.wait { items in
            items.contains { if case .notification("serverRequest/resolved", _) = $0 { true } else { false } }
        })
        await connection.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func noisyNotificationsAreDropped() async throws {
        let lines = try FixtureReplay.load("codex-initialize")
        let transport = ReplayTransport(lines)
        let connection = CodexConnection(transport: transport)
        let log = IncomingLog(connection)
        let answers = try await FixtureReplay.drive(lines, through: connection)
        #expect(answers.map(\.method) == ["initialize", "model/list", "collaborationMode/list", "thread/start"])
        #expect(answers.allSatisfy { if case .success = $0.result { true } else { false } })
        await transport.end()
        #expect(await log.waitUntilFinished())

        let methods = await log.notificationMethods
        #expect(methods.contains("thread/started"))
        #expect(methods.contains("skills/changed"))
        #expect(!methods.contains("remoteControl/status/changed"))
        #expect(await log.items.last == .ended(exitCode: 0, stderrTail: ""))
    }

    @Test(.timeLimit(.minutes(1)))
    func linesThatAreNotMessagesAreSkipped() async throws {
        let transport = ScriptedTransport()
        let connection = CodexConnection(transport: transport)
        let log = IncomingLog(connection)
        transport.sendRaw("not json")
        transport.sendRaw("[1,2]")
        transport.send(["method": "skills/changed", "params": [:]])
        #expect(await log.wait { $0 == [.notification(method: "skills/changed", params: [:])] })
        await connection.close()
    }

    static let captures: [String] = (Bundle.module.urls(forResourcesWithExtension: "jsonl", subdirectory: "Fixtures") ?? [])
        .map { $0.deletingPathExtension().lastPathComponent }
        .filter { !$0.hasPrefix("codex-history-") }
        .sorted()

    /// Each request gets the capture's own answer: a result, or the error the capture shows.
    @Test(.timeLimit(.minutes(1)), arguments: captures)
    func everyCaptureReplays(_ name: String) async throws {
        let lines = try FixtureReplay.load(name)
        let connection = CodexConnection(transport: ReplayTransport(lines), requestTimeout: .seconds(2))
        let answers = try await FixtureReplay.drive(lines, through: connection)
        let expected: [String] = lines.indices.compactMap { index in
            let line = lines[index]
            guard line.direction == .client, line.isRequest else { return nil }
            let answer = lines[(index + 1)...].first { $0.direction == .server && $0.isResponse && $0.id == line.id }
            if let message = answer?.message["error"]?["message"]?.stringValue { return "error: \(message)" }
            return answer == nil ? "no answer in the capture" : "ok: \(line.method ?? "")"
        }
        let actual: [String] = answers.map { answer in
            switch answer.result {
            case .success: "ok: \(answer.method)"
            case .failure(.rejected(_, let message)): "error: \(message)"
            case .failure(let error): "\(error)"
            }
        }
        #expect(actual == expected)
        await connection.close()
    }

    // MARK: - Ending

    @Test(.timeLimit(.minutes(1)))
    func pendingRequestsFailWhenTheConnectionEnds() async throws {
        let transport = ScriptedTransport(exitCode: 1, stderrTail: "boom\n")
        let connection = CodexConnection(transport: transport)
        let log = IncomingLog(connection)
        let pending = Task { try await connection.request("thread/start", [:]) }
        _ = try #require(await transport.waitForWrites(1))
        await transport.end()

        await #expect(throws: CodexError.closed) { try await pending.value }
        #expect(await log.waitUntilFinished())
        #expect(await log.items == [.ended(exitCode: 1, stderrTail: "boom")])
        await #expect(throws: CodexError.closed) { try await connection.request("model/list", [:]) }
        await #expect(throws: CodexError.closed) { try await connection.notify("initialized", .null) }
    }

    @Test(.timeLimit(.minutes(1)))
    func closeFailsPendingRequests() async throws {
        let transport = ScriptedTransport()
        let connection = CodexConnection(transport: transport)
        let pending = Task { try await connection.request("thread/start", [:]) }
        _ = try #require(await transport.waitForWrites(1))
        await connection.close()
        await #expect(throws: CodexError.closed) { try await pending.value }
    }

    @Test(.timeLimit(.minutes(1)))
    func unansweredRequestTimesOut() async throws {
        let transport = ScriptedTransport()
        let connection = CodexConnection(transport: transport, requestTimeout: .milliseconds(100))
        await #expect(throws: CodexError.timedOut) { try await connection.request("model/list", [:]) }
        await connection.close()
    }

    // MARK: - Process transport

    @Test(.timeLimit(.minutes(1)))
    func processTransportStopsItsGroup() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.script(#"sleep 30 & echo "$$ $!"; wait"#, in: folder)
        let transport = try ProcessTransport(executable: script, environment: ProcessInfo.processInfo.environment,
                                             folder: folder)
        var iterator = transport.lines.makeAsyncIterator()
        let announced = String(decoding: try #require(await iterator.next()), as: UTF8.self)
        let pids = announced.split(separator: " ").compactMap { pid_t($0) }
        try #require(pids.count == 2)
        defer {
            transport.terminateNow()
            if Self.isRunning(pids[1]), getpgid(pids[1]) == pids[0] { kill(pids[1], SIGKILL) }
        }
        #expect(Self.isRunning(pids[0]) && Self.isRunning(pids[1]))
        #expect(getpgid(pids[1]) == pids[0], "the background command is not in the server's group")

        await transport.close()
        #expect(Self.blockUntilGone(pids), "the server or its command survived close()")
        #expect(await transport.exitStatus().exitCode == 128 + SIGTERM)
    }

    @Test(.timeLimit(.minutes(1)))
    func processTransportFramesLinesAndEndsOnStdinClose() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.script(#"[ "$1" = app-server ] || exit 9; echo started >&2; exec cat"#, in: folder)
        let transport = try ProcessTransport(executable: script, environment: ProcessInfo.processInfo.environment,
                                             folder: folder)
        try await transport.write(Data(#"{"id":1}"#.utf8))
        var iterator = transport.lines.makeAsyncIterator()
        #expect(await iterator.next() == Data(#"{"id":1}"#.utf8))

        await transport.close()
        #expect(await iterator.next() == nil)
        let status = await transport.exitStatus()
        #expect(status.exitCode == 0)
        #expect(status.stderrTail == "started\n")
        await #expect(throws: CodexError.closed) { try await transport.write(Data("{}".utf8)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func connectionReportsTheServerExit() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.script(#"echo 'Codex is not logged in' >&2; exit 3"#, in: folder)
        let transport = try ProcessTransport(executable: script, environment: ProcessInfo.processInfo.environment,
                                             folder: folder)
        let connection = CodexConnection(transport: transport)
        let log = IncomingLog(connection)
        #expect(await log.waitUntilFinished())
        #expect(await log.items == [.ended(exitCode: 3, stderrTail: "Codex is not logged in")])
        await #expect(throws: CodexError.closed) {
            try await connection.initialize(clientName: "shuttle", version: "1.2")
        }
    }

    /// 4096 bytes back from the end is the middle of an "é".
    @Test(.timeLimit(.minutes(1)))
    func theStderrTailStartsAtACharacter() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.script(#"i=0; while [ $i -lt 3000 ]; do printf 'é'; i=$((i+1)); done >&2; printf x >&2"#,
                                     in: folder)
        let transport = try ProcessTransport(executable: script, environment: ProcessInfo.processInfo.environment,
                                             folder: folder)
        for await _ in transport.lines {}
        let tail = await transport.exitStatus().stderrTail
        #expect(tail == String(repeating: "é", count: 2047) + "x")
    }

    // MARK: - Helpers

    private static func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-transport-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// An executable stand-in for `codex`, run as `<script> app-server`.
    private static func script(_ body: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("codex")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Alive and not a zombie.
    private static func isRunning(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size == Int32(MemoryLayout<proc_bsdinfo>.size) else { return false }
        return info.pbi_status != SZOMB
    }

    private static func blockUntilGone(_ pids: [pid_t]) -> Bool {
        for _ in 0..<300 {
            if !pids.contains(where: isRunning) { return true }
            usleep(10_000)
        }
        return false
    }

    @Test func aLineParsesToWhatItDecodesTo() throws {
        let text = #"{"a":[1,2.5,-3e2,true,false,null,"é\n\u00e9",{}],"b":{"0":0,"1":1},"big":9007199254740993,"s":"1"}"#
        #expect(try JSONValue(parsing: Data(text.utf8)) == JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
        for wrong in ["", "{", "nonsense"] { #expect(CodexMessage.decode(Data(wrong.utf8)) == nil) }
    }
}
