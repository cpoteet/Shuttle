import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor @Suite struct ThreadImageTests {
    private static func picture(width: Int = 400, height: Int = 200) throws -> ShuttleCore.Attachment {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        return try #require(ResultImage.stored(base64: png.base64EncodedString(), mediaType: "image/png",
                                               name: "Image 1"))
    }

    private static func size(_ view: some View) -> CGSize {
        NSHostingView(rootView: view.frame(width: 680, alignment: .leading)).fittingSize
    }

    private static let generated = ToolCall(id: "g", name: "Image", kind: .image, summary: "Generating an image")

    @Test(arguments: ThreadDensity.allCases)
    func aGeneratedImageStandsInTheThread(_ density: ThreadDensity) throws {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.toolCall(ToolCall(id: "c", name: "Command", kind: .command, summary: "ls")))
        model.apply(.toolResult(ToolResult(toolCallID: "c", isError: false)))
        model.apply(.toolCall(Self.generated))
        model.apply(.toolResult(ToolResult(toolCallID: "g", isError: false, images: [try Self.picture()])))
        model.apply(.assistantText(messageID: "a", text: "Above."))
        let shown = ThreadRows.build(model: model, density: density).compactMap { row -> ToolKind? in
            if case .item(.tool(let call, _)) = row { call.kind } else { nil }
        }
        #expect(shown.contains(.image))
    }

    @Test func aPictureKeepsItsShapeAndIsNeverEnlarged() {
        #expect(GeneratedImageView.fitted(CGSize(width: 1360, height: 680)) == CGSize(width: 680, height: 340))
        #expect(GeneratedImageView.fitted(CGSize(width: 1000, height: 2080)) == CGSize(width: 250, height: 520))
        #expect(GeneratedImageView.fitted(CGSize(width: 100, height: 50)) == CGSize(width: 100, height: 50))
    }

    @Test func theSizeComesFromTheFile() throws {
        let source = ImageSource(fileURL: try Self.picture().fileURL, data: nil)
        #expect(source.pixelSize() == CGSize(width: 400, height: 200))
        #expect(ImageSource(fileURL: nil, data: Data([1])).pixelSize() == nil)
    }

    @Test func aRowHasItsHeightBeforeThePictureIsDecoded() throws {
        let result = ToolResult(toolCallID: "g", isError: false, images: [try Self.picture()])
        #expect(Self.size(GeneratedImageView(result: result, isRunning: false)).height == 200)
    }

    @Test func aRowWithoutAPictureSaysWhy() throws {
        let failed = ToolResult(toolCallID: "g", isError: true, text: "You've reached your image limit.")
        let done = ToolResult(toolCallID: "g", isError: false, images: [try Self.picture()])
        #expect(GeneratedImageView.status(of: nil, isRunning: true) == "Generating an image…")
        #expect(GeneratedImageView.status(of: nil, isRunning: false) == "The image wasn't finished.")
        #expect(GeneratedImageView.status(of: failed, isRunning: false) == "You've reached your image limit.")
        #expect(GeneratedImageView.status(of: done, isRunning: false) == nil)
    }

    @Test func aToolsPicturesAreInItsRowBeforeItIsOpened() throws {
        let call = ToolCall(id: "s", name: "Screenshot", kind: .other, summary: "Screenshot")
        let plain = ToolResult(toolCallID: "s", isError: false, text: "ok")
        let pictured = ToolResult(toolCallID: "s", isError: false, text: "ok", images: [try Self.picture()])
        let growth = Self.size(ToolRowView(call: call, result: pictured, isRunning: false)).height
            - Self.size(ToolRowView(call: call, result: plain, isRunning: false)).height
        #expect(growth >= AttachmentThumbnails.size)
    }
}
