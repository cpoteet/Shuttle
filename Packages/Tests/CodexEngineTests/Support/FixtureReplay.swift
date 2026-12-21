import Foundation
import ShuttleCore
@testable import CodexEngine

/// One line of a `codex-*.jsonl` capture: `{"dir":"client"|"server","t":<ms>,"msg":<JSON-RPC message>}`.
struct FixtureLine: Sendable {
    enum Direction: String, Sendable {
        case client, server
    }

    let direction: Direction
    let milliseconds: Double
    let message: JSONValue

    var method: String? { message["method"]?.stringValue }
    var id: JSONValue? { message["id"] }
    var params: JSONValue { message["params"] ?? .null }
    var isRequest: Bool { method != nil && id != nil }
    var isNotification: Bool { method != nil && id == nil }
    var isResponse: Bool { method == nil && id != nil }
}

enum FixtureReplay {
    struct NotACapture: Error, CustomStringConvertible {
        let name: String
        let line: Int
        var description: String { "\(name) line \(line) is not a {dir,t,msg} capture line" }
    }

    /// The outcome of one client request sent by `drive`.
    struct Answer: Sendable {
        let method: String
        let result: Result<JSONValue, CodexError>
    }

    static func url(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "Fixtures/\(name).jsonl"])
        }
        return url
    }

    /// `name` without the extension. Rollout files (`codex-history-*`) are not captures and throw.
    static func load(_ name: String) throws -> [FixtureLine] {
        let text = try String(contentsOf: url(name), encoding: .utf8)
        var lines: [FixtureLine] = []
        for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
            guard let dir = value["dir"]?.stringValue, let direction = FixtureLine.Direction(rawValue: dir),
                  let message = value["msg"], message.objectValue != nil else {
                throw NotACapture(name: name, line: offset + 1)
            }
            lines.append(FixtureLine(direction: direction, milliseconds: value["t"]?.numberValue ?? 0,
                                     message: message))
        }
        return lines
    }

    /// Sends the fixture's client lines through `connection` in order, one at a time.
    @discardableResult
    static func drive(_ lines: [FixtureLine], through connection: CodexConnection) async throws -> [Answer] {
        var answers: [Answer] = []
        for line in lines where line.direction == .client {
            if let method = line.method, line.isRequest {
                do {
                    let result = try await connection.request(method, line.params)
                    answers.append(Answer(method: method, result: .success(result)))
                } catch let error as CodexError {
                    answers.append(Answer(method: method, result: .failure(error)))
                }
            } else if let method = line.method {
                try await connection.notify(method, line.params)
            } else if let id = line.id {
                if let error = line.message["error"] {
                    try await connection.respondError(to: id, code: Int(error["code"]?.numberValue ?? 0),
                                                      message: error["message"]?.stringValue ?? "")
                } else {
                    try await connection.respond(to: id, result: line.message["result"] ?? .null)
                }
            }
        }
        return answers
    }

    static func encode(_ message: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(message)) ?? Data()
    }
}

/// Plays a capture back as the server. See docs/notes/implementation-notes.md#codex-fixture-replay
actor ReplayTransport: CodexTransport {
    nonisolated let lines: AsyncStream<Data>
    private nonisolated let continuation: AsyncStream<Data>.Continuation
    private let fixture: [FixtureLine]
    private let exit: (exitCode: Int32, stderrTail: String)
    /// Fixture request index → index of its response.
    private let responseOfRequest: [Int: Int]
    /// Fixture response index → index of its request.
    private let requestOfResponse: [Int: Int]

    /// Every line the code wrote, parsed.
    private(set) var written: [JSONValue] = []
    private var usedClientLines: Set<Int> = []
    private var deliveredServerLines: Set<Int> = []
    /// Fixture request index → the id the code sent for it.
    private var liveIDs: [Int: JSONValue] = [:]
    private var ended = false

    init(_ fixture: [FixtureLine], exitCode: Int32 = 0, stderrTail: String = "") {
        let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
        self.lines = lines
        self.continuation = continuation
        self.fixture = fixture
        self.exit = (exitCode, stderrTail)

        var responseOfRequest: [Int: Int] = [:]
        var requestOfResponse: [Int: Int] = [:]
        for (index, line) in fixture.enumerated() where line.direction == .client && line.isRequest {
            let answer = fixture.indices.dropFirst(index + 1).first {
                fixture[$0].direction == .server && fixture[$0].isResponse && fixture[$0].id == line.id
                    && requestOfResponse[$0] == nil
            }
            if let answer {
                responseOfRequest[index] = answer
                requestOfResponse[answer] = index
            }
        }
        self.responseOfRequest = responseOfRequest
        self.requestOfResponse = requestOfResponse

        let firstClient = fixture.firstIndex { $0.direction == .client } ?? fixture.endIndex
        for index in 0..<firstClient where !fixture[index].isResponse {
            continuation.yield(FixtureReplay.encode(fixture[index].message))
        }
        deliveredServerLines = Set(0..<firstClient)
    }

    init(fixture name: String, exitCode: Int32 = 0, stderrTail: String = "") throws {
        self.init(try FixtureReplay.load(name), exitCode: exitCode, stderrTail: stderrTail)
    }

    func write(_ line: Data) async throws {
        guard !ended else { throw CodexError.closed }
        let message = try JSONDecoder().decode(JSONValue.self, from: line)
        written.append(message)
        let method = message["method"]?.stringValue
        let id = message["id"]

        if let method, let id {
            guard let index = nextUnused(where: { $0.isRequest && $0.method == method }) else {
                continuation.yield(FixtureReplay.encode([
                    "id": id,
                    "error": ["code": -32601, "message": .string("ReplayTransport: no fixture request \(method)")],
                ]))
                return
            }
            liveIDs[index] = id
            deliver(after: index)
        } else if let method {
            if let index = nextUnused(where: { $0.isNotification && $0.method == method }) { deliver(after: index) }
        } else if let id {
            if let index = nextUnused(where: { $0.isResponse && $0.id == id }) { deliver(after: index) }
        }
    }

    func close() async { end() }

    nonisolated func terminateNow() { continuation.finish() }

    func exitStatus() async -> (exitCode: Int32, stderrTail: String) { exit }

    /// The server hangs up.
    func end() {
        ended = true
        continuation.finish()
    }

    private func nextUnused(where matches: (FixtureLine) -> Bool) -> Int? {
        let index = fixture.indices.first {
            fixture[$0].direction == .client && !usedClientLines.contains($0) && matches(fixture[$0])
        }
        if let index { usedClientLines.insert(index) }
        return index
    }

    private func deliver(after clientIndex: Int) {
        var index = clientIndex + 1
        while index < fixture.endIndex, fixture[index].direction == .server {
            if !deliveredServerLines.contains(index) { deliverServerLine(index) }
            index += 1
        }
        if let answer = responseOfRequest[clientIndex], !deliveredServerLines.contains(answer) {
            deliverServerLine(answer)
        }
    }

    /// A response waits until the code has sent its request.
    private func deliverServerLine(_ index: Int) {
        var message = fixture[index].message
        if fixture[index].isResponse {
            guard let request = requestOfResponse[index], let live = liveIDs[request],
                  case .object(var fields) = message else { return }
            fields["id"] = live
            message = .object(fields)
        }
        deliveredServerLines.insert(index)
        continuation.yield(FixtureReplay.encode(message))
    }
}
