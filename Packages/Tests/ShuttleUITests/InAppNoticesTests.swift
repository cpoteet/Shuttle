import AppKit
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
@testable import ShuttleUI

@MainActor
struct InAppNoticesTests {
    private let sleeper = NoticeSleeper()
    private let project = UUID()
    private let reply = SessionNotice.replyFinished(failed: false, followsTask: false)
    private let failure = SessionNotice.replyFinished(failed: true, followsTask: false)
    private let approval = SessionNotice.waiting(ApprovalRequest(
        id: "r", toolCallID: nil,
        kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil)))

    private func makeNotices() -> InAppNotices {
        let sleeper = sleeper
        return InAppNotices(sleep: { await sleeper.sleep($0) })
    }

    private func ref(_ id: String) -> SessionRef {
        SessionRef(engine: EngineID(rawValue: "one"), sessionID: id, projectID: project)
    }

    private func event(_ id: String, _ notice: SessionNotice) -> SessionNoticeEvent {
        SessionNoticeEvent(ref: ref(id), sessionTitle: id, agentName: "One", notice: notice)
    }

    private func show(_ event: SessionNoticeEvent, in notices: InAppNotices, status: SessionStatus = .working,
                      viewed: SessionRef? = nil, isInFront: Bool = true, choices: NoticeChoices = NoticeChoices()) {
        notices.show(event, status: status, viewed: viewed, isInFront: isInFront, choices: choices)
    }

    @Test func aTaskLightsTheRowOnlyWhenItFinishesTheSession() {
        for (status, lit) in [(SessionStatus.finished, true), (.working, false), (.failed, false), (.idle, false)] {
            let notices = makeNotices()
            show(event("a", .taskFinished(title: "Build", failed: false)), in: notices, status: status)
            #expect(notices.lit == (lit ? [ref("a")] : []))
            #expect(notices.pill == nil)
        }
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func whatEachNoticeShows() {
        let cases: [(SessionNotice, lit: Bool, pill: Bool)] = [
            (reply, true, false), (failure, true, true), (approval, true, true),
            (.waiting(ApprovalRequest(id: "q", toolCallID: nil, kind: .questions([]))), true, true),
            (.taskFinished(title: "Build", failed: false), false, false),
            (.taskFinished(title: "Build", failed: true), false, false),
        ]
        for (notice, lit, pill) in cases {
            let notices = makeNotices()
            show(event("a", notice), in: notices)
            #expect(notices.lit == (lit ? [ref("a")] : []))
            #expect(notices.pill == (pill ? event("a", notice) : nil))
        }
    }

    @Test func nothingForTheOpenSessionOrBehindAnotherApp() {
        let notices = makeNotices()
        show(event("a", approval), in: notices, viewed: ref("a"))
        show(event("a", approval), in: notices, isInFront: false)
        let elsewhere = SessionRef(engine: ref("a").engine, sessionID: "a", projectID: UUID())
        show(event("a", approval), in: notices, viewed: elsewhere)
        #expect(notices.lit.isEmpty)
        #expect(notices.pill == nil)
    }

    @Test func theSwitchesSilenceOnlyThePill() {
        for (notice, choices) in [(approval, NoticeChoices(tasks: false)), (failure, NoticeChoices(replies: false))] {
            let notices = makeNotices()
            show(event("a", notice), in: notices, choices: choices)
            #expect(notices.lit == [ref("a")])
            #expect(notices.pill == nil)
        }
    }

    @Test func lightAndPillEndAfterFiveSeconds() async {
        let notices = makeNotices()
        show(event("a", approval), in: notices)
        await until { sleeper.waiting == 1 }
        #expect(sleeper.durations == [.seconds(5)])
        #expect(notices.pill != nil)
        sleeper.wakeFirst()
        await until { notices.lit.isEmpty }
        #expect(notices.lit.isEmpty)
        #expect(notices.pill == nil)
    }

    @Test func aNewerPillReplacesTheOlder() async {
        let notices = makeNotices()
        show(event("a", approval), in: notices)
        await until { sleeper.waiting == 1 }
        show(event("b", approval), in: notices)
        await until { sleeper.waiting == 2 }
        #expect(notices.pill?.ref == ref("b"))
        sleeper.wakeFirst()
        await until { notices.lit == [ref("b")] }
        #expect(notices.lit == [ref("b")])
        #expect(notices.pill?.ref == ref("b"))
    }

    @Test func aSecondNoticeStartsTheSessionsTimeAgain() async {
        let notices = makeNotices()
        show(event("a", approval), in: notices)
        await until { sleeper.waiting == 1 }
        show(event("a", failure), in: notices)
        await until { sleeper.waiting == 2 }
        sleeper.wakeFirst()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(notices.lit == [ref("a")])
        #expect(notices.pill == event("a", failure))
    }

    @Test func dismissEndsBothAtOnce() {
        let notices = makeNotices()
        show(event("a", approval), in: notices)
        notices.dismiss(ref("b"))
        #expect(notices.pill != nil)
        notices.dismiss(ref("a"))
        #expect(notices.lit.isEmpty)
        #expect(notices.pill == nil)
    }

    @Test func aPillGoesWhenNothingIsAskedAnyMore() {
        let notices = makeNotices()
        show(event("a", approval), in: notices)
        for status in [SessionStatus.approval, .question, .failed] {
            #expect(notices.visiblePill { _ in status } != nil)
        }
        for status in [SessionStatus.working, .finished, .idle] {
            #expect(notices.visiblePill { _ in status } == nil)
        }
    }
}

private final class NoticeSleeper: Sendable {
    private let state = Mutex<(waiting: [CheckedContinuation<Void, Never>], durations: [Duration])>(([], []))

    var waiting: Int { state.withLock { $0.waiting.count } }
    var durations: [Duration] { state.withLock { $0.durations } }

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { waiter in
            state.withLock {
                $0.waiting.append(waiter)
                $0.durations.append(duration)
            }
        }
    }

    func wakeFirst() { state.withLock { $0.waiting.removeFirst() }.resume() }

    deinit { state.withLock { $0.waiting }.forEach { $0.resume() } }
}

@MainActor
struct NoticePillTests {
    @Test func pillText() {
        #expect(NoticePill.text(for: .approval) == "needs approval")
        #expect(NoticePill.text(for: .question) == "has a question")
        #expect(NoticePill.text(for: .failed) == "stopped with an error")
    }

    @Test func thePillFollowsTheSessionsTitle() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let workspace = Workspace(engines: [], storage: storage)
        defer { workspace.terminateAllNow() }
        let project = workspace.addProject(storage.appendingPathComponent("one"))
        let ref = workspace.newSession(in: project.id, engine: EngineID(rawValue: "one"))
        let request = ApprovalRequest(
            id: "r", toolCallID: nil,
            kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))
        await workspace.controller(for: ref).model.apply(.approvalRequested(request))
        let notices = InAppNotices()
        notices.show(SessionNoticeEvent(ref: ref, sessionTitle: "New session", agentName: "One",
                                        notice: .waiting(request)),
                     status: .approval, viewed: nil, isInFront: true, choices: NoticeChoices())
        workspace.rename(ref, to: "Release notes")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 80), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: NoticePill(notices: notices, workspace: workspace))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let texts = try await AccessibilityText.read(in: host) { $0.contains { $0.contains("needs approval") } }
        #expect(texts.contains { $0.contains("Release notes") }, "\(texts)")
    }
}
