import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#git-in-the-work-line
/// What the subagents of a saved session did with git, by the session's call that started each.
enum ClaudeSubagentGit {
    static func events(in folder: URL) -> [EngineEvent] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let agents = names.filter { $0.hasSuffix(metaSuffix) }.sorted().compactMap { name -> (call: String, file: URL)? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let call = (try? JSONDecoder().decode(Meta.self, from: data))?.toolUseId else { return nil }
            return (call, folder.appendingPathComponent(name.dropLast(metaSuffix.count) + ".jsonl"))
        }
        let calls = Set(agents.map(\.call))
        var parents: [String: String] = [:]
        var found: [(call: String, actions: [GitAction])] = []
        for (agent, transcript) in zip(agents, read(agents.map(\.file))) {
            for started in transcript.agentCalls where calls.contains(started) { parents[started] = agent.call }
            if !transcript.actions.isEmpty { found.append((agent.call, transcript.actions)) }
        }
        return found.map { .gitActions(toolCallID: ClaudeTools.root(of: $0.call, in: parents), $0.actions) }
    }

    private static let metaSuffix = ".meta.json"

    private struct Meta: Decodable { let toolUseId: String? }

    private struct Transcript {
        var actions: [GitAction] = []
        var agentCalls: [String] = []
    }

    private static func read(_ files: [URL]) -> [Transcript] {
        let found = Mutex(Array(repeating: Transcript(), count: files.count))
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            let transcript = read(files[index])
            found.withLock { $0[index] = transcript }
        }
        return found.withLock { $0 }
    }

    /// Decodes only the lines that can matter: a session can have over 100 MB of these.
    private static func read(_ file: URL) -> Transcript {
        var transcript = Transcript()
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return transcript }
        var open: [String: WireContentBlock] = [:]
        guard bash.isIn(data) && git.isIn(data) || agent.isIn(data) else { return transcript }
        JSONLines.forEachLine(in: data) { line in
            let isCommand = bash.isIn(line) && git.isIn(line)
            let isAgent = !isCommand && agent.isIn(line)
            let isResult = !open.isEmpty && result.isIn(line)
            guard isCommand || isAgent || isResult else { return }
            switch ClaudeWireEvent.decode(line) {
            case .assistant(let message, _, _):
                for block in message.content where block.type == "tool_use" {
                    guard let id = block.id, let name = block.name else { continue }
                    if name == "Bash" { open[id] = block }
                    if ClaudeTools.agentTools.contains(name) { transcript.agentCalls.append(id) }
                }
            case .user(let line):
                for wire in line.results {
                    guard let call = open.removeValue(forKey: wire.toolUseID), let name = call.name else { continue }
                    transcript.actions += ClaudeTools.gitActions(toolName: name, input: call.input, wire: wire,
                                                                 result: line.toolUseResult)
                }
            default:
                break
            }
        }
        return transcript
    }

    private static let bash = BytePattern(#""name":"Bash""#)
    private static let agent = BytePattern(#""name":"Agent""#)
    private static let git = BytePattern("git ")
    private static let result = BytePattern(#""tool_result""#)
}
