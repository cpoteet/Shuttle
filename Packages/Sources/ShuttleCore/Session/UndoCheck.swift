import CryptoKit
import Foundation

// See docs/notes/implementation-notes.md#undo
enum UndoCheck {
    /// `known` is false without recorded hashes: then only the preview's other files are listed.
    static func changedSince(preview: [String], own: [String], recorded: [String: Data]?,
                             current: [String: Data?]) -> (paths: [String], known: Bool) {
        let ownSet = Set(own)
        func editedSince(_ path: String) -> Bool {
            guard let recorded else { return false }
            guard let before = recorded[path], let now = current[path] ?? nil else { return true }
            return before != now
        }
        var paths: [String] = []
        for path in preview where !paths.contains(path) && (!ownSet.contains(path) || editedSince(path)) {
            paths.append(path)
        }
        for path in own where !paths.contains(path) && editedSince(path) {
            paths.append(path)
        }
        return (paths, recorded != nil)
    }

    @concurrent
    static func hashes(of paths: [String]) async -> [String: Data?] {
        var result: [String: Data?] = [:]
        for path in paths { result[path] = hash(of: path) }
        return result
    }

    private static func hash(of path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return Data(hasher.finalize())
    }
}

// See docs/notes/implementation-notes.md#undo
public enum UndoAvailability: Sendable, Equatable {
    case available
    /// The agent started the turn: Undo rewinds to the nearest earlier message, so it also undoes the reply before.
    case availableFromEarlierReply
    case running
    /// The agent started the turn and no earlier turn has a message to rewind to.
    case noUndoPoint
    case undone, unsupported
    /// Only commands changed files in the turn, which Undo doesn't restore.
    case onlyCommands
}

public struct UndoPlan: Sendable, Equatable {
    /// The turn whose card asked.
    public let turnID: String
    /// The turn whose message the undo rewinds to: `turnID`, or an earlier turn when the agent started this one.
    public let anchorTurnID: String
    /// Everything the undo restores, later replies' files included.
    public let files: [String]
    /// Files a later reply or someone else changed since this reply.
    public let changedSince: [String]
    /// False without recorded hashes: then whether this reply's own files changed since is unknown.
    public let isKnown: Bool
    public let mustAsk: Bool
    public let error: String?
    /// The thread's turn count when the plan was made.
    public let turnCount: Int
    /// Each named file's hash when the plan was made; nil for a file that could not be read.
    let contents: [String: Data?]

    public init(turnID: String, files: [String], changedSince: [String], isKnown: Bool, mustAsk: Bool,
                error: String?, turnCount: Int, anchorTurnID: String? = nil) {
        self.init(turnID: turnID, files: files, changedSince: changedSince, isKnown: isKnown, mustAsk: mustAsk,
                  error: error, turnCount: turnCount, anchorTurnID: anchorTurnID, contents: [:])
    }

    init(turnID: String, files: [String], changedSince: [String], isKnown: Bool, mustAsk: Bool,
         error: String?, turnCount: Int, anchorTurnID: String? = nil, contents: [String: Data?]) {
        self.turnID = turnID
        self.anchorTurnID = anchorTurnID ?? turnID
        self.files = files
        self.changedSince = changedSince
        self.isKnown = isKnown
        self.mustAsk = mustAsk
        self.error = error
        self.turnCount = turnCount
        self.contents = contents
    }

    init(turnID: String, refusal: String, turnCount: Int) {
        self.init(turnID: turnID, files: [], changedSince: [], isKnown: false, mustAsk: true, error: refusal,
                  turnCount: turnCount)
    }

    public var undoesEarlierReply: Bool { anchorTurnID != turnID }

    /// Whether `fresh` shows what this plan showed when it was confirmed.
    func stillHolds(against fresh: UndoPlan) -> Bool {
        fresh.files == files && fresh.changedSince == changedSince && fresh.turnCount == turnCount
            && fresh.anchorTurnID == anchorTurnID && fresh.contents == contents
    }
}

public enum UndoResult: Sendable, Equatable {
    case restored
    /// The situation changed since the plan: nothing was restored, and this fresh plan must be confirmed instead.
    case changed(UndoPlan)
    /// `lastError` says why.
    case failed
}
