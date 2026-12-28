import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ShuttleCore

private typealias Attachment = ShuttleCore.Attachment

final class AttachmentIntakeTests {
    private let root: URL
    private let store: URL
    private let intake: AttachmentIntake

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AttachmentIntakeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = root.appendingPathComponent("Store", isDirectory: true)
        intake = AttachmentIntake(store: store)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private static func image(width: Int, height: Int, noise: Bool = false) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        if noise {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            var generator = SystemRandomNumberGenerator()
            for index in stride(from: 0, to: bytes.count, by: 8) {
                let value = generator.next() as UInt64
                withUnsafeBytes(of: value) { raw in
                    for offset in 0..<min(8, bytes.count - index) { bytes[index + offset] = raw[offset] }
                }
            }
            for index in stride(from: 3, to: bytes.count, by: 4) { bytes[index] = 255 }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: width * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        return context.makeImage()!
    }

    private static func clearImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    private static func encode(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static let canEncodeHEIC: Bool = encode(image(width: 4, height: 4), as: .heic) != nil

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func writeImage(width: Int, height: Int, type: UTType, named name: String,
                            noise: Bool = false) throws -> URL {
        let data = try #require(Self.encode(Self.image(width: width, height: height, noise: noise), as: type))
        return try write(data, named: name)
    }

    private func attachment(_ outcome: AttachmentIntake.Outcome) throws -> Attachment {
        guard case .attachment(let attachment) = outcome else {
            return try #require(nil as Attachment?, "Expected an attachment, got \(outcome)")
        }
        return attachment
    }

    private func prepared(_ attachments: [Attachment]) throws -> [Attachment] {
        try intake.prepareForSend(attachments).get()
    }

    private static func pixelSize(of data: Data) -> (width: Int, height: Int, type: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height, type)
    }

    private static func averagePixel(of data: Data) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drawn ? pixel : nil
    }

    private func isInStore(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.deletingLastPathComponent().standardizedFileURL.path == store.standardizedFileURL.path
    }

    // MARK: - Intake

    @Test func pastedImageDataBecomesFile() throws {
        let png = try #require(Self.encode(Self.image(width: 40, height: 30), as: .png))
        let pasted = try attachment(intake.intake(imageData: png, typeIdentifier: UTType.png.identifier))

        #expect(pasted.kind == .image)
        #expect(pasted.name == "Pasted image.png")
        #expect(pasted.mediaType == "image/png")
        let url = try #require(pasted.fileURL)
        #expect(isInStore(url))
        #expect(url.pathExtension == "png")
        #expect(UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil)
        #expect(try Data(contentsOf: url) == png)

        let sent = try prepared([pasted])
        #expect(sent.first?.data == png)
    }

    @Test func pastedNonPNGDataIsStoredAsPNG() throws {
        let tiff = try #require(Self.encode(Self.image(width: 40, height: 30), as: .tiff))
        let pasted = try attachment(intake.intake(imageData: tiff, typeIdentifier: UTType.tiff.identifier))

        let url = try #require(pasted.fileURL)
        #expect(url.pathExtension == "png")
        #expect(pasted.mediaType == "image/png")
        let stored = try #require(Self.pixelSize(of: Data(contentsOf: url)))
        #expect(stored.type == UTType.png.identifier)
        #expect(stored.width == 40 && stored.height == 30)
    }

    @Test func undecodablePastedDataIsRefused() {
        let outcome = intake.intake(imageData: Data("not an image".utf8), typeIdentifier: UTType.png.identifier)
        #expect(outcome == .refused("Pasted image.png can't be read."))
    }

    @Test(.enabled(if: canEncodeHEIC, "This system can't encode HEIC, so no HEIC file can be made to test with."))
    func heicBecomesPNG() throws {
        let heic = try writeImage(width: 64, height: 48, type: .heic, named: "photo.heic")
        let photo = try attachment(intake.intake(fileURL: heic))

        #expect(photo.kind == .image)
        #expect(photo.name == "photo.heic")
        #expect(photo.mediaType == "image/png")
        let url = try #require(photo.fileURL)
        #expect(isInStore(url))
        let stored = try #require(Self.pixelSize(of: Data(contentsOf: url)))
        #expect(stored.type == UTType.png.identifier)
        #expect(stored.width == 64 && stored.height == 48)
    }

    @Test func tiffBecomesPNG() throws {
        let tiff = try writeImage(width: 64, height: 48, type: .tiff, named: "scan.tiff")
        let scan = try attachment(intake.intake(fileURL: tiff))

        #expect(scan.kind == .image)
        #expect(scan.mediaType == "image/png")
        #expect(isInStore(scan.fileURL))
    }

    @Test func smallImageIsUntouched() throws {
        let url = try writeImage(width: 100, height: 80, type: .png, named: "small.png")
        let original = try Data(contentsOf: url)
        let small = try attachment(intake.intake(fileURL: url))

        #expect(small.kind == .image)
        #expect(small.name == "small.png")
        #expect(small.mediaType == "image/png")
        #expect(small.fileURL?.path == url.standardizedFileURL.path)

        let sent = try #require(try prepared([small]).first)
        #expect(sent.id == small.id)
        #expect(sent.fileURL?.path == url.standardizedFileURL.path)
        #expect(sent.mediaType == "image/png")
        #expect(sent.data == original)
    }

    @Test func jpegAndGifKeepTheirTypes() throws {
        let jpeg = try attachment(intake.intake(fileURL: writeImage(width: 20, height: 20, type: .jpeg,
                                                                    named: "a.jpg")))
        let gif = try attachment(intake.intake(fileURL: writeImage(width: 20, height: 20, type: .gif,
                                                                   named: "b.gif")))
        #expect(jpeg.mediaType == "image/jpeg")
        #expect(gif.mediaType == "image/gif")
        #expect(!isInStore(jpeg.fileURL) && !isInStore(gif.fileURL))
    }

    @Test func largeImageIsDownscaled() throws {
        let url = try writeImage(width: 4000, height: 3000, type: .png, named: "large.png")
        let large = try attachment(intake.intake(fileURL: url))
        #expect(large.fileURL?.path == url.standardizedFileURL.path)

        let sent = try #require(try prepared([large]).first)
        #expect(sent.id == large.id)
        #expect(sent.name == "large.png")
        #expect(sent.kind == .image)
        #expect(sent.mediaType == "image/jpeg")
        #expect(isInStore(sent.fileURL))
        let data = try #require(sent.data)
        let size = try #require(Self.pixelSize(of: data))
        #expect(size.type == UTType.jpeg.identifier)
        #expect(size.width == 2000 && size.height == 1500)
        let stored = try #require(sent.fileURL)
        #expect(try Data(contentsOf: stored) == data)
    }

    @Test func transparencyIsFlattenedOntoWhite() throws {
        let clear = try #require(Self.encode(Self.clearImage(width: 2100, height: 10), as: .png))
        let url = try write(clear, named: "clear.png")
        let screenshot = try attachment(intake.intake(fileURL: url))

        let sent = try #require(try prepared([screenshot]).first)
        #expect(sent.mediaType == "image/jpeg")
        let data = try #require(sent.data)
        let pixel = try #require(Self.averagePixel(of: data))
        #expect(pixel[0] > 240 && pixel[1] > 240 && pixel[2] > 240)
    }

    @Test func downscaleAppliesOrientation() throws {
        let rotated = try #require(Self.encode(Self.image(width: 4000, height: 3000), as: .jpeg,
                                               properties: [kCGImagePropertyOrientation: 6]))
        let url = try write(rotated, named: "portrait.jpg")
        let portrait = try attachment(intake.intake(fileURL: url))

        let sent = try #require(try prepared([portrait]).first)
        let data = try #require(sent.data)
        let size = try #require(Self.pixelSize(of: data))
        #expect(size.width == 1500 && size.height == 2000)
    }

    @Test func conversionAppliesOrientation() throws {
        let rotated = try #require(Self.encode(Self.image(width: 64, height: 48), as: .tiff,
                                               properties: [kCGImagePropertyOrientation: 6]))
        let url = try write(rotated, named: "rotated.tiff")
        let converted = try attachment(intake.intake(fileURL: url))

        let stored = try #require(converted.fileURL)
        let size = try #require(Self.pixelSize(of: Data(contentsOf: stored)))
        #expect(size.width == 48 && size.height == 64)
    }

    @Test func heavyImageWithinSizeIsReencoded() throws {
        let url = try writeImage(width: 1200, height: 1000, type: .png, named: "noise.png", noise: true)
        #expect(try Data(contentsOf: url).count > 1_500_000)
        let heavy = try attachment(intake.intake(fileURL: url))

        let sent = try #require(try prepared([heavy]).first)
        #expect(sent.mediaType == "image/jpeg")
        let data = try #require(sent.data)
        let size = try #require(Self.pixelSize(of: data))
        #expect(size.width == 1200 && size.height == 1000)
    }

    @Test func pdfOverThirtyMegabytesIsRefused() throws {
        let url = root.appendingPathComponent("huge.pdf")
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data("%PDF-1.7\n".utf8)))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 30_000_001)
        try handle.close()
        #expect(intake.intake(fileURL: url) == .refused("huge.pdf is larger than 30 MB."))

        let limit = root.appendingPathComponent("limit.pdf")
        #expect(FileManager.default.createFile(atPath: limit.path, contents: Data("%PDF-1.7\n".utf8)))
        let limitHandle = try FileHandle(forWritingTo: limit)
        try limitHandle.truncate(atOffset: 30_000_000)
        try limitHandle.close()
        guard case .attachment(let document) = intake.intake(fileURL: limit) else {
            Issue.record("a PDF of exactly 30 MB was refused")
            return
        }
        #expect(document.kind == .document)
    }

    @Test func pdfIsDocument() throws {
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let consumer = try #require(CGDataConsumer(data: pdfData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 50, height: 50))
        context.endPDFPage()
        context.closePDF()
        let url = try write(pdfData as Data, named: "notes.pdf")

        let document = try attachment(intake.intake(fileURL: url))
        #expect(document.kind == .document)
        #expect(document.name == "notes.pdf")
        #expect(document.mediaType == "application/pdf")
        #expect(document.fileURL?.path == url.standardizedFileURL.path)

        let sent = try #require(try prepared([document]).first)
        #expect(sent.data == pdfData as Data)
    }

    @Test func textFileIsFile() throws {
        let url = try write(Data("hello".utf8), named: "readme.txt")
        let file = try attachment(intake.intake(fileURL: url))

        #expect(file.kind == .file)
        #expect(file.name == "readme.txt")
        #expect(file.mediaType == nil)
        #expect(file.fileURL?.path == url.standardizedFileURL.path)

        let sent = try #require(try prepared([file]).first)
        #expect(sent == file)
        #expect(sent.data == nil)
    }

    @Test func undecodableImageIsFile() throws {
        let url = try write(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8), named: "icon.svg")
        let file = try attachment(intake.intake(fileURL: url))
        #expect(file.kind == .file)
        #expect(file.mediaType == nil)
    }

    @Test func folderDropBecomesExtraFolder() throws {
        let folder = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        guard case .extraFolder(let url) = intake.intake(fileURL: folder) else {
            Issue.record("Expected an extra folder")
            return
        }
        #expect(url.path == folder.standardizedFileURL.path)
    }

    @Test func symlinkIsFollowedForTypeAndKeepsItsPath() throws {
        let target = try writeImage(width: 30, height: 30, type: .png, named: "target.png")
        let link = root.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let linked = try attachment(intake.intake(fileURL: link))
        #expect(linked.kind == .image)
        #expect(linked.name == "link.png")
        #expect(linked.fileURL?.path == link.standardizedFileURL.path)
    }

    @Test func missingFileIsRefusedAtIntake() {
        let url = root.appendingPathComponent("ghost.txt")
        #expect(intake.intake(fileURL: url) == .refused("ghost.txt can't be read."))
    }

    @Test func missingFileIsRefusedAtSend() throws {
        let kept = try write(Data("keep".utf8), named: "kept.txt")
        let gone = try writeImage(width: 10, height: 10, type: .png, named: "gone.png")
        let first = try attachment(intake.intake(fileURL: kept))
        let second = try attachment(intake.intake(fileURL: gone))
        try FileManager.default.removeItem(at: gone)

        let result = intake.prepareForSend([first, second])
        #expect(result == .failure(AttachmentProblem("gone.png is no longer there.")))
    }

    @Test func attachmentWithoutFileKeepsItsBytes() throws {
        let inline = Attachment(kind: .image, name: "image", mediaType: "image/png", fileURL: nil,
                                data: Data([1, 2, 3]))
        #expect(try prepared([inline]) == [inline])
    }

    @Test func removeStoredFilesKeepsNewer() throws {
        let files = FileManager.default
        try files.createDirectory(at: store, withIntermediateDirectories: true)
        let cutoff = Date(timeIntervalSince1970: 2_000_000)
        let old = store.appendingPathComponent("old.png")
        let new = store.appendingPathComponent("new.png")
        let folder = store.appendingPathComponent("folder", isDirectory: true)
        let nested = folder.appendingPathComponent("nested.png")
        let outside = root.appendingPathComponent("outside.png")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in [old, new, nested, outside] { try Data([1]).write(to: file) }
        for (url, date) in [(old, cutoff.addingTimeInterval(-1)), (new, cutoff), (nested, cutoff.addingTimeInterval(-60)),
                            (folder, cutoff.addingTimeInterval(-60)), (outside, cutoff.addingTimeInterval(-60))] {
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }

        intake.removeStoredFiles(olderThan: cutoff)

        #expect(!files.fileExists(atPath: old.path))
        #expect(files.fileExists(atPath: new.path))
        #expect(files.fileExists(atPath: nested.path))
        #expect(files.fileExists(atPath: outside.path))
    }

    @Test func removeStoredFilesSparesThoseInUse() throws {
        let files = FileManager.default
        try files.createDirectory(at: store, withIntermediateDirectories: true)
        let (used, unused) = (store.appendingPathComponent("used.png"), store.appendingPathComponent("unused.png"))
        for file in [used, unused] { try Data([1]).write(to: file) }

        intake.removeStoredFiles(olderThan: .distantFuture, keeping: [used])

        #expect(files.fileExists(atPath: used.path))
        #expect(!files.fileExists(atPath: unused.path))
    }

    @Test func inlineBytesAreStoredOnce() throws {
        let inline = Attachment(kind: .image, name: "image", mediaType: "image/png", fileURL: nil,
                                data: Data([1, 2, 3]))
        let url = try #require(intake.storedFile(of: inline))
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(url.pathExtension == "png")
        #expect(intake.storedFile(of: inline) == url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.path).count == 1)
    }

    @Test func aFileOfItsOwnIsNotStoredAgain() {
        let file = root.appendingPathComponent("notes.md")
        let attachment = Attachment(kind: .file, name: "notes.md", mediaType: nil, fileURL: file, data: nil)
        #expect(intake.storedFile(of: attachment) == file)
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test func removeStoredFilesWithoutAStoreDoesNothing() {
        intake.removeStoredFiles(olderThan: Date())
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }
}
