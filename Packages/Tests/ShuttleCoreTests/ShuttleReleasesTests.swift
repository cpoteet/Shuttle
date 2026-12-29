import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

/// GitHub's answer about Shuttle; without one, a Mac that has no connection.
private final class FakeReleasePage: Sendable {
    struct Offline: Error {}

    private struct State {
        var body: String?
        var status = 200
        var requests: [URLRequest] = []
    }

    private let state = Mutex(State())
    let gate = Gate()

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func release(_ tag: String) { answer(#"{"tag_name": "\#(tag)", "html_url": "https://example.com"}"#) }
    func answer(_ body: String?, status: Int = 200) {
        state.withLock { ($0.body, $0.status) = (body, status) }
    }

    func releases(installed: String = "2026.12.1", app: String = "com.siolon.Shuttle") -> ShuttleReleases? {
        ShuttleReleases(app: AppIdentity(bundleIdentifier: app), version: installed) { request in
            self.state.withLock { $0.requests.append(request) }
            await self.gate.pass()
            let (body, status) = self.state.withLock { ($0.body, $0.status) }
            guard let body, let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            else { throw Offline() }
            return (Data(body.utf8), response)
        }
    }
}

@MainActor
final class ShuttleReleasesTests {
    private final class Clock: Sendable {
        private let value = Mutex(Date(timeIntervalSince1970: 1_000_000))
        var now: Date { value.withLock { $0 } }
        func advance(hours: Double) { value.withLock { $0 += hours * 3600 } }
    }

    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleReleasesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let clock = Clock()
    private let page = FakeReleasePage()

    deinit { try? FileManager.default.removeItem(at: storage) }

    private func makeWorkspace(installed: String = "2026.12.1") -> Workspace {
        let clock = clock
        return Workspace(engines: [], storage: storage, now: { clock.now },
                         shuttleReleases: page.releases(installed: installed))
    }

    // MARK: - The question

    @Test func theRequestSaysNothingAboutTheMac() async throws {
        page.release("2026.12.2")
        _ = await page.releases()?.latest()
        let request = try #require(page.requests.first)
        #expect(request.url?.absoluteString == "https://api.github.com/repos/cpoteet/Shuttle/releases/latest")
        #expect(request.allHTTPHeaderFields == ["User-Agent": "Shuttle", "Accept-Language": "en",
                                                "Accept": "application/vnd.github+json"])
        #expect(!request.httpShouldHandleCookies && request.httpBody == nil)
    }

    @Test func onlyTheReleasedAppAsks() {
        #expect(page.releases() != nil)
        #expect(page.releases(app: "com.siolon.Shuttle.dev") == nil)
        #expect(page.releases(installed: "unknown") == nil)
    }

    @Test(arguments: [(#"{"tag_name": "2026.12.2"}"#, 200, .version(CLIVersion(2026, 12, 2))),
                      (#"{"message": "Not Found"}"#, 404, .unreadable), ("", 200, .unreadable),
                      ("{}", 403, .unreadable), ("{}", 429, .unreadable), ("{}", 503, .unreachable),
                      (nil, 200, .unreachable)] as [(String?, Int, HomebrewReleases.Answer)])
    func readsTheAnswer(_ body: String?, status: Int, expected: HomebrewReleases.Answer) async {
        page.answer(body, status: status)
        #expect(await page.releases()?.latest() == expected)
    }

    // MARK: - The notice

    @Test(arguments: [("2026.12.1", false), ("2026.11.9", false), ("2026.12.2", true), ("2026.12.10", true),
                      ("2027.1.1", true)])
    func onlyANewerReleaseIsOffered(_ latest: String, isOffered: Bool) async {
        page.release(latest)
        let workspace = makeWorkspace()
        #expect(workspace.shuttleRelease == nil)
        await workspace.appBecameActive()
        #expect((workspace.shuttleRelease != nil) == isOffered)
    }

    @Test func theLinksLeadToTheNewsSinceThisVersion() async throws {
        page.release("2026.12.3")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        let release = try #require(workspace.shuttleRelease)
        #expect(release.latest == CLIVersion(2026, 12, 3))
        #expect(release.whatsNew.absoluteString == "https://shuttle.siolon.com/whats-new.html#from=2026.12.1")
        #expect(ShuttleRelease.download.absoluteString
            == "https://github.com/cpoteet/Shuttle/releases/latest/download/Shuttle.zip")
    }

    @Test func asksEverySixHoursAndRemembersAcrossALaunch() async {
        page.release("2026.12.2")
        await makeWorkspace().appBecameActive()
        clock.advance(hours: 5.9)
        let relaunched = makeWorkspace()
        #expect(relaunched.shuttleRelease != nil)
        await relaunched.appBecameActive()
        #expect(page.requests.count == 1)
        clock.advance(hours: 0.1)
        await relaunched.appBecameActive()
        #expect(page.requests.count == 2)
    }

    @Test func withoutAnAnswerTheNextActivationAsksAgain() async {
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        page.release("2026.12.2")
        await workspace.appBecameActive()
        #expect(page.requests.count == 2)
        #expect(workspace.shuttleRelease != nil)
    }

    @Test(arguments: [403, 429])
    func aSiteThatHasHadEnoughIsLeftAloneForSixHours(_ status: Int) async {
        page.answer("{}", status: status)
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        await workspace.appBecameActive()
        #expect(page.requests.count == 1)
        page.release("2026.12.2")
        clock.advance(hours: 6)
        await workspace.appBecameActive()
        #expect(workspace.shuttleRelease != nil)
    }

    @Test func anActivationDuringACheckStartsNoOther() async {
        page.release("2026.12.2")
        page.gate.hold()
        let workspace = makeWorkspace()
        let first = Task { await workspace.appBecameActive() }
        let deadline = ContinuousClock.now + .seconds(5)
        while page.gate.waiting == 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        await workspace.appBecameActive()
        page.gate.release()
        await first.value
        #expect(page.requests.count == 1)
    }

    @Test func hidingLastsAWeekWhateverComesOut() async {
        page.release("2026.12.2")
        let workspace = makeWorkspace()
        await workspace.appBecameActive()
        workspace.hideShuttleRelease()
        #expect(workspace.shuttleRelease == nil)

        page.release("2026.12.3")
        clock.advance(hours: 24 * 6)
        let relaunched = makeWorkspace()
        await relaunched.appBecameActive()
        #expect(page.requests.count == 2)
        #expect(relaunched.shuttleRelease == nil)

        clock.advance(hours: 24)
        await relaunched.appBecameActive()
        #expect(relaunched.shuttleRelease?.latest == CLIVersion(2026, 12, 3))
    }

    @Test func installingItEndsTheNotice() async {
        page.release("2026.12.2")
        await makeWorkspace().appBecameActive()
        #expect(makeWorkspace(installed: "2026.12.2").shuttleRelease == nil)
    }
}
