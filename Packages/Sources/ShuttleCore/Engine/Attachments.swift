import Foundation

public struct Attachment: Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable { case image, document, file }

    public let id: UUID
    public let kind: Kind
    public let name: String
    public let mediaType: String?
    /// nil only for a history image whose bytes are inline.
    public let fileURL: URL?
    /// Image or document bytes, when known.
    public let data: Data?

    public init(id: UUID = UUID(), kind: Kind, name: String, mediaType: String?, fileURL: URL?, data: Data?) {
        self.id = id
        self.kind = kind
        self.name = name
        self.mediaType = mediaType
        self.fileURL = fileURL
        self.data = data
    }
}
