import Foundation

public enum ToolKind: Sendable, Equatable {
    case read, edit, command, search, fetch, subagent, question, plan, checklist, image, sentFiles, drawing, other
}

public struct ToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: ToolKind
    public let summary: String
    public let filePath: String?
    public let input: String?
    /// What the subagent this call started did to the repository's history.
    public var subagentGitActions: [GitAction] = []
    /// What the agent called the work that ended with this call.
    public var workTitle: String?

    public init(id: String, name: String, kind: ToolKind, summary: String, filePath: String? = nil,
                input: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.summary = summary
        self.filePath = filePath
        self.input = input
    }
}

public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case context, added, removed }

    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct DiffHunk: Sendable, Equatable {
    public let oldStart: Int
    public let oldLines: Int
    public let newStart: Int
    public let newLines: Int
    public let lines: [DiffLine]

    public init(oldStart: Int, oldLines: Int, newStart: Int, newLines: Int, lines: [DiffLine]) {
        self.oldStart = oldStart
        self.oldLines = oldLines
        self.newStart = newStart
        self.newLines = newLines
        self.lines = lines
    }
}

public struct FileChange: Sendable, Equatable {
    public enum LineCount: Sendable, Equatable {
        case inHunks
        case totals(added: Int, removed: Int)
        case unknown
    }

    public let path: String
    public let isNewFile: Bool
    public let isDeleted: Bool
    /// Changed by a command and not by the agent's edit tools.
    public let isFromCommand: Bool
    public let hunks: [DiffHunk]
    public let lineCount: LineCount

    public init(path: String, isNewFile: Bool, isDeleted: Bool = false, isFromCommand: Bool = false,
                hunks: [DiffHunk], lineCount: LineCount = .inHunks) {
        self.path = path
        self.isNewFile = isNewFile
        self.isDeleted = isDeleted
        self.isFromCommand = isFromCommand
        self.hunks = hunks
        self.lineCount = lineCount
    }

    public var added: Int {
        if case .totals(let added, _) = lineCount { added } else { count(.added) }
    }
    public var removed: Int {
        if case .totals(_, let removed) = lineCount { removed } else { count(.removed) }
    }

    private func count(_ kind: DiffLine.Kind) -> Int {
        hunks.reduce(0) { total, hunk in total + hunk.lines.count { $0.kind == kind } }
    }
}

/// Who said no to a tool call. `unknown`: the agent's records don't say.
public enum Refuser: Sendable, Equatable { case user, agent, hook, unknown }

/// A picture as the agent last looked at it, for when its file is gone.
public struct SavedCopy: Sendable, Equatable {
    public let picture: Attachment
    /// The file was written again between that look and the sending.
    public let isEarlier: Bool

    public init(picture: Attachment, isEarlier: Bool) {
        self.picture = picture
        self.isEarlier = isEarlier
    }
}

/// Something a tool gave the user: a file on this Mac, a page at an address, or a drawing as HTML or SVG.
public enum ToolOutput: Sendable, Equatable {
    case file(path: String, copy: SavedCopy? = nil)
    case page(URL, title: String)
    case drawing(title: String, code: String)
}

public struct ToolResult: Sendable, Equatable {
    public let toolCallID: String
    public let isError: Bool
    /// Capped at 100_000 characters by the engine.
    public let text: String?
    /// nil for a call nobody refused.
    public let refusedBy: Refuser?
    public let fileChange: FileChange?
    /// What a command changed in the repository.
    public var commandChanges: [FileChange]
    /// What a command did to the repository's history.
    public let gitActions: [GitAction]
    public let images: [Attachment]
    public let outputs: [ToolOutput]
    /// What a web search says the pages it found are called.
    public let pageTitles: [URL: String]

    public init(toolCallID: String, isError: Bool, text: String? = nil, refusedBy: Refuser? = nil,
                fileChange: FileChange? = nil, commandChanges: [FileChange] = [], gitActions: [GitAction] = [],
                images: [Attachment] = [], outputs: [ToolOutput] = [], pageTitles: [URL: String] = [:]) {
        self.toolCallID = toolCallID
        self.isError = isError
        self.text = text
        self.refusedBy = refusedBy
        self.fileChange = fileChange
        self.commandChanges = commandChanges
        self.gitActions = gitActions
        self.images = images
        self.outputs = outputs
        self.pageTitles = pageTitles
    }

    /// Both agents name a page a search found by `title` and `url`.
    package static func pageTitles(in found: [JSONValue]) -> [URL: String] {
        Dictionary(found.compactMap { page in
            guard let title = page["title"]?.stringValue, let url = page["url"]?.stringValue.flatMap(URL.init(string:)),
                  ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            return (url, title)
        }, uniquingKeysWith: { first, _ in first })
    }
}
