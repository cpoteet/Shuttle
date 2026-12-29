import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor @Suite struct SignInCardTests {
    private static let icons = ToolServerIcons(folder: FileManager.default.temporaryDirectory
        .appendingPathComponent("shuttle-no-icons", isDirectory: true)) { _ in nil }

    private static func card(_ names: [String], left: Int, _ state: ServerSignIn? = nil, tools: Int? = nil) -> SignInCard {
        SignInCard(servers: names.map { ToolServer(id: $0, name: $0, source: .user, toolCount: tools, startsOn: true) },
                   left: left, state: state, icons: icons, onList: {}, onSignIn: {})
    }

    @Test func oneServerSaysWhereItsSignInIs() {
        for (card, title, detail) in [
            (Self.card(["Mail"], left: 1), "Sign in to Mail", "This session can’t use its tools until you do."),
            (Self.card(["Mail"], left: 1, .waiting), "Signing in to Mail…", "Finish in your browser, then come back here."),
            (Self.card(["Mail"], left: 1, .failed("Denied")), "Couldn’t sign in to Mail", "Denied"),
            (Self.card(["Mail"], left: 1, .failed(nil)), "Couldn’t sign in to Mail", "Nothing has changed, so you can try again."),
            (Self.card(["Mail"], left: 0, tools: 8), "Mail is connected", "Its 8 tools are ready to use."),
            (Self.card(["Mail"], left: 0), "Mail is connected", "Its tools are ready to use."),
        ] {
            #expect(card.title == title)
            #expect(card.detail == detail)
        }
    }

    @Test func severalServersAreCounted() {
        let names = ["Mail", "Docs", "Tasks"]
        #expect(Self.card(names, left: 3).title == "3 MCP servers need you to sign in")
        #expect(Self.card(names, left: 1).title == "1 MCP server needs you to sign in")
        #expect(Self.card(names, left: 0).title == "All 3 MCP servers are connected")
        #expect(Self.card(names, left: 3).detail == "Mail, Docs, and Tasks")
    }

    /// The thread must not jump while the browser is open.
    @Test func everyStateIsAsTall() {
        let heights = [Self.card(["Mail"], left: 1), Self.card(["Mail"], left: 1, .waiting),
                       Self.card(["Mail"], left: 1, .failed(nil)), Self.card(["Mail"], left: 0, tools: 8)].map {
            NSHostingView(rootView: $0.frame(width: 600)).fittingSize.height
        }
        #expect(Set(heights).count == 1, "\(heights)")
    }
}
