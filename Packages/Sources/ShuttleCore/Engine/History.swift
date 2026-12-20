import Foundation

public struct SessionSummary: Sendable, Equatable, Identifiable {
    public let id: String
    public let engine: EngineID
    public let folder: URL
    public let title: String
    public let updatedAt: Date

    public init(id: String, engine: EngineID, folder: URL, title: String, updatedAt: Date) {
        self.id = id
        self.engine = engine
        self.folder = folder
        self.title = title
        self.updatedAt = updatedAt
    }
}

public struct UserMessage: Sendable, Equatable {
    public let id: UUID
    public let text: String
    public let attachments: [Attachment]
    public let isCommand: Bool

    public init(id: UUID = UUID(), text: String, attachments: [Attachment] = [], isCommand: Bool = false) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.isCommand = isCommand
    }
}

public enum HistoryEntry: Sendable, Equatable {
    case userMessage(UserMessage)
    case event(EngineEvent)
}

/// `files` lists what an undo would restore; it is empty after a real undo.
public struct FileUndo: Sendable, Equatable {
    public let canUndo: Bool
    public let files: [String]
    public let error: String?

    public init(canUndo: Bool, files: [String], error: String?) {
        self.canUndo = canUndo
        self.files = files
        self.error = error
    }
}
