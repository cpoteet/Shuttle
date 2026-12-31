import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@Suite struct SessionStartTests {
    private let home = URL(fileURLWithPath: "/Users/chris")
    private let folder = URL(fileURLWithPath: "/Users/chris/Code/Shuttle")

    @Test func aFolderIsNamedWithItsPath() {
        #expect(SessionStart.title(.folder, folder: folder) == "What should we do in Shuttle?")
        #expect(SessionStart.title(.folder, folder: folder, name: "My app") == "What should we do in My app?")
        #expect(SessionStart.detail(.folder, folder: folder, agentName: "Claude", home: home) == "~/Code/Shuttle")
    }

    @Test func withoutAFolderItSaysTheAgentAsks() {
        #expect(SessionStart.title(.noFolder, folder: folder) == "What do you want to work on?")
        #expect(SessionStart.detail(.noFolder, folder: folder, agentName: "Codex", home: home)
            == "No folder. Codex asks where before it saves a file.")
    }

    @Test func untilAFolderIsChosenItAsksForOne() {
        #expect(SessionStart.title(.unchosen, folder: folder) == "Where do you want to work?")
        #expect(SessionStart.detail(.unchosen, folder: folder, agentName: "Claude", home: home)
            == "Choose a folder, or start without one.")
    }

    // MARK: - Problems

    private static let problem = "Codex was not found in Homebrew."

    @MainActor private static func failedStart() -> SessionController {
        let nowhere = URL(fileURLWithPath: "/nonexistent")
        let controller = SessionController(engine: ClaudeEngine(projectsRoot: nowhere, tasksRoot: nowhere),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/p/Shuttle")))
        controller.model.apply(.failure(message: problem))
        return controller
    }

    @MainActor private static func texts(in view: some View) async throws -> [String] {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return try await AccessibilityText.read(in: host)
    }

    @MainActor @Test func theStartShowsWhatWentWrong() async throws {
        let model = Self.failedStart().model
        let start = SessionStart(place: .folder, folder: folder, agentName: "Codex",
                                 problem: SessionStart.problem(in: model), ribbon: RibbonOnce()) {}
        let texts = try await Self.texts(in: start)
        #expect(texts.contains(Self.problem), "\(texts)")
        #expect(texts.contains("Change folder"), "\(texts)")
    }

    @MainActor @Test func theThreadLeavesTheProblemToTheStart() async throws {
        let controller = Self.failedStart()
        let thread = try await Self.texts(in: ThreadView(controller: controller, density: .summary))
        #expect(thread.contains(Self.problem), "\(thread)")
        let start = try await Self.texts(in: ThreadView(controller: controller, density: .summary, isStart: true))
        #expect(!start.contains(Self.problem), "\(start)")
    }

    @MainActor @Test func aStartWithoutAProblemShowsNone() {
        #expect(SessionStart.problem(in: SessionModel()) == nil)
    }
}
