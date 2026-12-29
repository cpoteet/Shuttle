import Foundation
import Synchronization
@testable import ShuttleCore

/// Opens a page and then waits for the test to say how the sign-in went.
final class SignInScript: Sendable {
    static let page = URL(string: "https://example.com/authorize")!

    private struct State {
        var page = SignInScript.page
        var asked: [String] = []
        var waiting: CheckedContinuation<Void, any Error>?
        var holdsPage = false
        var held: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())
    var asked: [String] { state.withLock { $0.asked } }
    func use(_ page: URL) { state.withLock { $0.page = page } }

    func holdPage() { state.withLock { $0.holdsPage = true } }
    var isHeld: Bool { state.withLock { $0.held != nil } }
    func releasePage() {
        state.withLock { state in
            defer { state.held = nil }
            return state.held
        }?.resume()
    }

    func run(_ server: String, _ open: OpenSignInPage) async throws {
        if state.withLock({ $0.holdsPage }) {
            await withCheckedContinuation { continuation in state.withLock { $0.held = continuation } }
        }
        try await open(state.withLock { $0.page })
        try await withCheckedThrowingContinuation { continuation in
            state.withLock {
                $0.asked.append(server)
                $0.waiting = continuation
            }
        }
    }

    func finish(_ result: Result<Void, any Error>) {
        state.withLock { state in
            defer { state.waiting = nil }
            return state.waiting
        }?.resume(with: result)
    }
}
