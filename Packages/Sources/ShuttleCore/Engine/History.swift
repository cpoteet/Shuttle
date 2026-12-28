import Foundation

public struct SessionSummary: Sendable, Equatable, Identifiable {
    public let id: String
    public let engine: EngineID
    public let folder: URL
    public let title: String
    public let updatedAt: Date
    /// A name someone or the agent gave, not the first words.
    public let hasTitle: Bool

    public init(id: String, engine: EngineID, folder: URL, title: String, updatedAt: Date, hasTitle: Bool = false) {
        self.id = id
        self.engine = engine
        self.folder = folder
        self.title = title
        self.updatedAt = updatedAt
        self.hasTitle = hasTitle
    }
}

public struct UserMessage: Sendable, Equatable {
    public let id: UUID
    public let text: String
    public let attachments: [Attachment]
    public let isCommand: Bool
    /// nil when the saved history has no time for it.
    public let sentAt: Date?

    public init(id: UUID = UUID(), text: String, attachments: [Attachment] = [], isCommand: Bool = false,
                sentAt: Date? = nil) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.isCommand = isCommand
        self.sentAt = sentAt
    }
}

public enum HistoryEntry: Sendable, Equatable {
    case userMessage(UserMessage)
    case event(EngineEvent)
}
