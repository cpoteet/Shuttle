import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite(.serialized) struct SetupViewsTests {
    private static let claude = SetupStepsTests.agent("claude", "Claude Code", .signedOut)

    @MainActor private final class Pressed {
        var all: [String] = []
        var actions: SetupActions {
            SetupActions(signIn: { self.all.append("sign in \($0.rawValue)") }, cancel: { self.all.append("cancel \($0.rawValue)") },
                         useAnyway: { self.all.append("anyway \($0.rawValue)") },
                         chooseFolder: { self.all.append("choose") }, noFolder: { self.all.append("none") })
        }
    }

    private static func host(_ view: some View, width: CGFloat = 900, height: CGFloat = 700) -> NSView {
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private static func checklist(_ agents: [SetupAgent], hasFolder: Bool = false, _ pressed: Pressed = Pressed()) -> NSView {
        host(SetupChecklist(steps: SetupSteps(agents: agents, hasFolder: hasFolder), actions: pressed.actions, isLeaving: false))
    }

    private static func texts(_ view: NSView, _ awaited: String) async throws -> [String] {
        try await AccessibilityText.read(in: view) { $0.contains(awaited) }
    }

    private static func expect(_ texts: [String], has: [String], hasNot: [String] = []) {
        for text in has { #expect(texts.contains(text), "\(text) in \(texts)") }
        for text in hasNot { #expect(!texts.contains(text), "\(text) in \(texts)") }
    }

    private static let elsewhere = "You have Claude Code from somewhere else. Shuttle uses the Homebrew version, and your "
        + "sign-in and sessions carry over."

    // MARK: - Installing

    @Test func installingIsACommandToCopy() async throws {
        let agents = [SetupStepsTests.agent("claude", "Claude Code", .notInstalled),
                      SetupStepsTests.agent("codex", "Codex", .notInstalled)]
        let texts = try await Self.texts(Self.checklist(agents), "Get Shuttle ready")
        Self.expect(texts, has: ["Get Shuttle ready", "Install an agent", "One is enough.", "Claude Code", "brew install claude",
                                 "Codex", "brew install codex", "No Homebrew, or rather not use a terminal?",
                                 "See the setup guide", "Sign in", "Choose a folder"],
                    hasNot: [Self.elsewhere, "Choose folder"])
        #expect(texts.filter { $0 == "Copy" }.count == 2)
    }

    @Test func aCopyFromElsewhereIsMentioned() async throws {
        let agents = [SetupStepsTests.agent("claude", "Claude Code", .notInstalled, elsewhere: true)]
        Self.expect(try await Self.texts(Self.checklist(agents), Self.elsewhere), has: [Self.elsewhere])
    }

    // MARK: - Signing in

    @Test func oneAgentHasOneButton() async throws {
        let pressed = Pressed()
        let view = Self.checklist([Self.claude], pressed)
        Self.expect(try await Self.texts(view, "Sign in"),
                    has: ["Claude Code is installed", "Sign in to Claude Code", "Sign in", "Opens your browser.",
                          "I use a key or gateway Shuttle can’t see"], hasNot: ["Get Codex", "One is enough. Both open your browser."])
        #expect(try await AccessibilityText.press("Sign in", in: view))
        #expect(try await AccessibilityText.press("I use a key or gateway Shuttle can’t see", in: view))
        #expect(pressed.all == ["sign in claude", "anyway claude"])
    }

    @Test func twoAgentsHaveAButtonEach() async throws {
        let pressed = Pressed()
        let view = Self.checklist([Self.claude, SetupStepsTests.agent("codex", "Codex", .signedOut)], pressed)
        Self.expect(try await Self.texts(view, "Sign in to Codex"),
                    has: ["Sign in to Claude Code", "Sign in to Codex", "One is enough. Both open your browser."],
                    hasNot: ["Opens your browser."])
        #expect(try await AccessibilityText.press("Sign in to Codex", in: view))
        #expect(pressed.all == ["sign in codex"])
    }

    @Test func whileItWaitsItCanBeCanceled() async throws {
        let pressed = Pressed()
        let view = Self.checklist([SetupStepsTests.agent("claude", "Claude Code", .signedOut, signIn: .waiting)], pressed)
        Self.expect(try await Self.texts(view, "Cancel"), has: ["Finish in your browser, then come back here.", "Cancel"],
                    hasNot: ["Sign in", "Opens your browser."])
        #expect(try await AccessibilityText.press("Cancel", in: view))
        #expect(pressed.all == ["cancel claude"])
    }

    @Test func aFailureOffersTheCommand() async throws {
        let pressed = Pressed()
        let view = Self.checklist([SetupStepsTests.agent("claude", "Claude Code", .signedOut, signIn: .failed)], pressed)
        Self.expect(try await Self.texts(view, "Try again"),
                    has: ["Couldn’t sign in to Claude Code.", "Try again", "claude login", "Copy"], hasNot: ["Cancel"])
        #expect(try await AccessibilityText.press("Try again", in: view))
        #expect(pressed.all == ["sign in claude"])
    }

    // MARK: - The folder

    @Test func theFolderStepHasBothWays() async throws {
        let pressed = Pressed()
        let view = Self.checklist([SetupStepsTests.agent("claude", "Claude Code", .ready)], pressed)
        Self.expect(try await Self.texts(view, "Choose folder"), has: ["Signed in to Claude Code", "Choose folder", "No folder"])
        #expect(try await AccessibilityText.press("Choose folder", in: view))
        #expect(try await AccessibilityText.press("No folder", in: view))
        #expect(pressed.all == ["choose", "none"])
    }

    /// The window at its smallest beside the widest sidebar.
    @Test func itFitsTheSmallestWindow() throws {
        let agents = ["Claude Code", "Codex"].map { SetupStepsTests.agent($0, $0, .notInstalled, elsewhere: true) }
        let view = SetupColumn(steps: SetupSteps(agents: agents, hasFolder: false), actions: Pressed().actions, isLeaving: false,
                               showsMark: false)
        let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 500, height: 468))
        #expect(size.width <= 500 && size.height <= 468, "\(size)")
    }

    // MARK: - By keyboard

    private static func press(_ code: UInt16, _ characters: String, in window: NSWindow) async {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        try? await Task.sleep(for: .milliseconds(60))
    }

    private static func window(_ view: NSView) async -> NSWindow {
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(150))
        return window
    }

    @Test(arguments: [(AgentState.signedOut, AgentSignInState?.none, "sign in claude"), (.signedOut, .failed, "sign in claude"),
                      (.signedOut, .waiting, "cancel claude"), (.ready, nil, "choose")])
    func returnAndEscapePressTheStepsOwnButton(_ state: AgentState, _ signIn: AgentSignInState?, _ pressed: String) async {
        let log = Pressed()
        let window = await Self.window(Self.checklist([SetupStepsTests.agent("claude", "Claude Code", state, signIn: signIn)], log))
        defer { window.close() }
        if signIn == .waiting { await Self.press(53, "\u{1B}", in: window) } else { await Self.press(36, "\r", in: window) }
        #expect(log.all == [pressed])
    }

    // MARK: - Under a saved thread

    @Test func aThreadSaysWhatItNeeds() async throws {
        func row(_ state: AgentState, _ signIn: AgentSignInState? = nil) -> NSView {
            Self.host(SetupThreadRow(agent: SetupStepsTests.agent("codex", "Codex", state, signIn: signIn), actions: Pressed().actions),
                      width: 680, height: 200)
        }
        let signedOut = "Sign in to Codex to continue this thread", missing = "Install Codex to continue this thread"
        Self.expect(try await Self.texts(row(.signedOut), signedOut), has: [signedOut, "Sign in"])
        Self.expect(try await Self.texts(row(.notInstalled), missing), has: [missing, "brew install codex", "Copy"], hasNot: ["Sign in"])
        Self.expect(try await Self.texts(row(.signedOut, .waiting), "Cancel"), has: ["Finish in your browser, then come back here."])
        Self.expect(try await Self.texts(row(.signedOut, .failed), "Try again"), has: ["Try again", "codex login", "Copy"])
    }

    // MARK: - In Settings

    @Test func settingsHaveOnlyTheOpenStep() async throws {
        let pressed = Pressed()
        func pane(_ agent: SetupAgent) -> NSView {
            Self.host(AgentPane(agent: AgentSettings(
                id: agent.id, items: AgentDefaultsItems(name: agent.name, catalog: .empty, modes: [], supportsFast: true,
                                                        defaults: AgentDefaults()),
                advisory: "Old", installation: "Codex 1.0.0 · Homebrew", setup: agent.step, setupActions: pressed.actions,
                set: { _ in })))
        }
        let none = ["Model", "Effort", "Fast mode", "Permission mode", "Default", "Old", "Command line tool", "Choose a folder"]
        let signedOut = pane(SetupStepsTests.agent("codex", "Codex", .signedOut))
        Self.expect(try await Self.texts(signedOut, "Set up Codex"),
                    has: ["Set up Codex", "Its models and settings appear once it’s ready.", "Sign in to Codex", "Sign in"], hasNot: none)
        #expect(try await AccessibilityText.press("Sign in", in: signedOut))
        #expect(pressed.all == ["sign in codex"])
        Self.expect(try await Self.texts(pane(SetupStepsTests.agent("codex", "Codex", .notInstalled)), "Install Codex"),
                    has: ["Install Codex", "brew install codex"], hasNot: none + ["One is enough."])
    }
}
