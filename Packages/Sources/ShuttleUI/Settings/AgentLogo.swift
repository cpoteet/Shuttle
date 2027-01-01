import AppKit
import ShuttleCore
import SwiftUI

struct AgentLogo: View {
    static let inRow: CGFloat = 16
    static let inCard: CGFloat = 24
    static let inTitle: CGFloat = 32

    private static var read: [String: NSImage] = [:]

    private let logo: EngineLogo?
    private let size: CGFloat

    init(_ logo: EngineLogo?, size: CGFloat) {
        self.logo = logo
        self.size = size
    }

    var body: some View {
        Group {
            if let image = logo.flatMap(Self.image) {
                Image(nsImage: image).renderingMode(.template).resizable()
            } else {
                Image(systemName: "terminal").font(.symbol(size * 0.8))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func image(for logo: EngineLogo) -> NSImage? {
        if let image = read[logo.svg] { return image }
        guard let image = NSImage(data: Data(logo.svg.utf8)), image.isValid else { return nil }
        image.isTemplate = true
        read[logo.svg] = image
        return image
    }
}
