import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct AgentLogoTests {
    private static let square = EngineLogo(
        svg: #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path d="M0 0H10V10H0z"/></svg>"#)

    @Test func isATemplate() throws {
        let image = try #require(AgentLogo.image(for: Self.square))
        #expect(image.isTemplate && image.isValid && image.size == NSSize(width: 10, height: 10))
    }

    @Test func isReadOnce() throws {
        let image = AgentLogo.image(for: Self.square)
        #expect(image != nil && image === AgentLogo.image(for: Self.square))
    }

    @Test func brokenTextGivesNothing() {
        #expect(AgentLogo.image(for: EngineLogo(svg: "<svg")) == nil)
        #expect(AgentLogo.image(for: EngineLogo(svg: "")) == nil)
    }

    @Test(arguments: [16.0, 32.0])
    func keepsItsSizeWithOrWithoutALogo(_ size: CGFloat) {
        for logo in [Self.square, nil, EngineLogo(svg: "<svg")] {
            #expect(NSHostingView(rootView: AgentLogo(logo, size: size)).fittingSize == CGSize(width: size, height: size))
        }
    }
}
