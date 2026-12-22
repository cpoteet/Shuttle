import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

/// Homebrew's site: answers by package name, else fails like a Mac without a connection.
final class FakeHomebrewSite: Sendable {
    struct Offline: Error {}

    private struct State {
        var answers: [String: String] = [:]
        var status = 200
        var requests: [URLRequest] = []
    }

    private let state = Mutex(State())
    /// Each request waits here before its answer.
    let gate = Gate()

    var requests: [URLRequest] { state.withLock { $0.requests } }
    /// The package of each request.
    var asked: [String] { requests.compactMap { $0.url?.deletingPathExtension().lastPathComponent } }

    var releases: HomebrewReleases { HomebrewReleases { try await self.answer($0) } }

    func answer(_ package: String, with body: String) { state.withLock { $0.answers[package] = body } }
    func release(_ package: String, _ version: String) { answer(package, with: #"{"version": "\#(version)"}"#) }
    func setStatus(_ status: Int) { state.withLock { $0.status = status } }
    func disconnect() { state.withLock { $0.answers = [:] } }

    private func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        state.withLock { $0.requests.append(request) }
        await gate.pass()
        let url = try #require(request.url)
        let package = url.deletingPathExtension().lastPathComponent
        let (body, status) = state.withLock { ($0.answers[package], $0.status) }
        guard let body else { throw Offline() }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        return (Data(body.utf8), try #require(response))
    }
}

extension HomebrewInstall {
    static func fake(_ package: String, isCask: Bool = true) throws -> HomebrewInstall {
        let folder = isCask ? "Caskroom" : "Cellar"
        let executable = URL(fileURLWithPath: "/opt/shuttle-fake-brew/\(folder)/\(package)/1.0.0/agent")
        return try #require(HomebrewInstall(executable: executable, prefixes: ["/opt/shuttle-fake-brew"]))
    }
}

@Suite struct HomebrewReleasesTests {
    private let site = FakeHomebrewSite()

    @Test(arguments: [("claude-code@latest", true, "https://formulae.brew.sh/api/cask/claude-code@latest.json"),
                      ("codex", false, "https://formulae.brew.sh/api/formula/codex.json")])
    func requestsNameOnlyThePackage(_ package: String, isCask: Bool, address: String) async throws {
        let install = try HomebrewInstall.fake(package, isCask: isCask)
        _ = await site.releases.latest(of: install)
        #expect(site.requests == [HomebrewReleases.request(for: install)])
        let request = try #require(site.requests.first)
        #expect(request.url?.absoluteString == address)
        #expect(request.httpMethod == "GET")
        #expect(request.allHTTPHeaderFields == ["User-Agent": "Shuttle", "Accept-Language": "en"])
        #expect(!request.httpShouldHandleCookies)
        #expect(request.httpBody == nil && request.httpBodyStream == nil)
    }

    @Test func readsBothAnswerShapes() async throws {
        let cask = try HomebrewInstall.fake("agent")
        let formula = try HomebrewInstall.fake("agent", isCask: false)
        let caskBody = #"{"token": "agent", "version": "2.1.355", "sha256": "0"}"#
        let formulaBody = #"{"name": "agent", "versions": {"stable": "0.180.0", "head": "HEAD", "bottle": true}}"#

        site.answer("agent", with: caskBody)
        #expect(await site.releases.latest(of: cask) == .version(CLIVersion(2, 1, 355)))
        #expect(await site.releases.latest(of: formula) == .unreadable)

        site.answer("agent", with: formulaBody)
        #expect(await site.releases.latest(of: formula) == .version(CLIVersion(0, 180, 0)))
        #expect(await site.releases.latest(of: cask) == .unreadable)
    }

    @Test(arguments: ["", "<html>", "[]", "{}", #"{"version": 2}"#, #"{"version": "latest"}"#])
    func anythingElseIsUnreadable(_ body: String) async throws {
        site.answer("agent", with: body)
        #expect(await site.releases.latest(of: try .fake("agent")) == .unreadable)
    }

    @Test func aFailedRequestIsUnreachable() async throws {
        #expect(await site.releases.latest(of: try .fake("agent")) == .unreachable)
    }

    @Test(arguments: [(429, .unreachable), (500, .unreachable), (503, .unreachable), (404, .unreadable)]
        as [(Int, HomebrewReleases.Answer)])
    func anOutageIsUnreachable(status: Int, answer: HomebrewReleases.Answer) async throws {
        site.answer("agent", with: "<html>")
        site.setStatus(status)
        #expect(await site.releases.latest(of: try .fake("agent")) == answer)
    }
}
