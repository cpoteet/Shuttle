import Foundation
import Testing
@testable import ShuttleCore

@MainActor
struct NoticeQueueTests {
    /// A notification center whose answers the test holds back.
    @MainActor private final class Center {
        var authorization = NoticeAuthorization.allowed
        var grants = true
        var holdsAuthorization = false
        private(set) var added: [Int] = []
        private(set) var asked = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        var isHeld: Bool { !waiters.isEmpty }

        func release() {
            let held = waiters
            waiters = []
            held.forEach { $0.resume() }
        }

        private func hold() async { await withCheckedContinuation { waiters.append($0) } }

        func makeQueue() -> NoticeQueue<Int> {
            NoticeQueue(authorization: { [self] in
                if holdsAuthorization { await hold() }
                return authorization
            }, ask: { [self] in
                asked += 1
                await hold()
                authorization = grants ? .allowed : .blocked
                return grants
            }, add: { [self] post in
                // The first takes longest, so posts delivered side by side would arrive reversed.
                try? await Task.sleep(for: .milliseconds(max(0, 40 - post * 10)))
                added.append(post)
            })
        }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func postsArriveInOrder() async {
        let center = Center()
        let queue = center.makeQueue()
        for post in 1...4 { queue.post(post) }
        await waitUntil { center.added.count == 4 }
        #expect(center.added == [1, 2, 3, 4])
        queue.post(5)
        await waitUntil { center.added.count == 5 }
        #expect(center.added.last == 5)
    }

    @Test func anUnansweredPromptDropsLaterPosts() async {
        let center = Center()
        center.authorization = .undecided
        center.holdsAuthorization = true
        let queue = center.makeQueue()
        queue.post(1)
        await waitUntil { center.isHeld }
        queue.post(2)
        center.holdsAuthorization = false
        center.release()
        await waitUntil { center.asked == 1 && center.isHeld }
        queue.post(3)
        center.release()
        await waitUntil { center.added == [1] }
        queue.post(4)
        await waitUntil { center.added.count > 1 }
        #expect(center.added == [1, 4])
        #expect(center.asked == 1)
    }

    @Test func aRefusedOrBlockedPostIsNotAdded() async {
        let center = Center()
        center.authorization = .undecided
        center.grants = false
        let queue = center.makeQueue()
        queue.post(1)
        await waitUntil { center.isHeld }
        center.release()
        await waitUntil { center.authorization == .blocked }
        queue.post(2)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(center.added.isEmpty)
        #expect(center.asked == 1)
    }
}
