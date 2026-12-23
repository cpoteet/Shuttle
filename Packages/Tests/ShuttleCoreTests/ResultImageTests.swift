import Foundation
import Testing
@testable import ShuttleCore

@Suite struct ResultImageTests {
    private static let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    private static func withFolder(_ body: (URL) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-images-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func bytesGoToAFileAndNotIntoMemory() throws {
        try Self.withFolder { folder in
            let image = try #require(ResultImage.stored(base64: Self.bytes.base64EncodedString(),
                                                        mediaType: "image/jpeg", name: "Image 1", in: folder))
            #expect(image.data == nil)
            #expect(image.kind == .image)
            #expect(image.name == "Image 1")
            let file = try #require(image.fileURL)
            #expect(file.pathExtension == "jpeg")
            #expect(try Data(contentsOf: file) == Self.bytes)
        }
    }

    @Test func theSamePictureIsStoredOnce() throws {
        try Self.withFolder { folder in
            let encoded = Self.bytes.base64EncodedString()
            let first = try #require(ResultImage.stored(base64: encoded, mediaType: "image/png", name: "a", in: folder))
            let again = try #require(ResultImage.stored(base64: encoded, mediaType: "image/png", name: "a", in: folder))
            let other = try #require(ResultImage.stored(base64: Data([9]).base64EncodedString(),
                                                        mediaType: "image/png", name: "a", in: folder))
            #expect(first == again)
            #expect(other.id != first.id)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        }
    }

    @Test func aFolderThatCannotBeWrittenKeepsTheBytes() throws {
        let image = try #require(ResultImage.stored(base64: Self.bytes.base64EncodedString(), mediaType: "image/png",
                                                    name: "a", in: URL(fileURLWithPath: "/dev/null/images")))
        #expect(image.fileURL == nil)
        #expect(image.data == Self.bytes)
    }

    @Test(arguments: ["", "!!!"])
    func whatIsNoPictureGivesNone(_ base64: String) {
        #expect(ResultImage.stored(base64: base64, mediaType: "image/png", name: "a") == nil)
    }

    @Test func aFileOnDiskIsUsedWhereItIs() throws {
        try Self.withFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "a picture.png")
            try Self.bytes.write(to: file)
            let plain = try #require(ResultImage.onDisk(file.path, name: "a"))
            let asURL = try #require(ResultImage.onDisk(file.absoluteString, name: "a"))
            #expect(plain.fileURL?.path == file.path)
            #expect(asURL == plain)
            #expect(ResultImage.onDisk(folder.appending(path: "gone.png").path, name: "a") == nil)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)],
                                                  ofItemAtPath: file.path)
            #expect(ResultImage.onDisk(file.path, name: "a")?.id != plain.id, "a file written again is a new picture")
        }
    }
}
