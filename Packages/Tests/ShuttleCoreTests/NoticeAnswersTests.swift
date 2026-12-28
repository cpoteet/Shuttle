import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class NoticeAnswersTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleNoticeAnswersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let engine = SuspendFakeEngine { _ in SuspendFakeSession() }
    private lazy var workspace = Workspace(engines: [engine], storage: storage)
    private lazy var answers = NoticeAnswers(workspace: workspace) { [unowned self] in gone += $0 }
    private var gone: [String] = []

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func command(_ id: String, _ command: String = "git push") -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: nil, kind: .tool(name: "Run", summary: command, detail: nil,
                                                             sessionRule: "this command", switchMode: nil),
                        toolKind: .command)
    }

    private func liveSession(hasFolder: Bool = true) async throws -> (SessionRef, SessionController) {
        let folder = URL(fileURLWithPath: "/tmp/shuttle-notice-answers", isDirectory: true)
        let project = hasFolder ? workspace.addProject(folder).id : Project.noFolderID
        let ref = workspace.newSession(in: project, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.send("go")
        await waitFor { !self.engine.sessions.isEmpty }
        let session = try #require(engine.sessions.last)
        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        session.emit(.turnStarted(.user))
        await waitFor { controller.model.isTurnRunning }
        return (ref, controller)
    }

    private func ask(_ request: ApprovalRequest, in controller: SessionController) async throws -> ApprovalRequest {
        engine.sessions.last?.emit(.approvalRequested(request))
        await waitFor { controller.model.pendingApprovals.contains { $0.id == request.id } }
        return try #require(controller.model.pendingApprovals.first { $0.id == request.id })
    }

    private var responses: [String] { engine.sessions.flatMap(\.responses) }

    @Test func anAnswerReachesTheSessionOnce() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        #expect(answers.isOpen("n1"))
        await answers.answer("n1", with: .allow)
        await answers.answer("n1", with: .deny(message: nil, interrupt: true))
        #expect(responses == ["0"])
        #expect(controller.model.pendingApprovals.isEmpty)
        #expect(!answers.isOpen("n1"))
        workspace.terminateAllNow()
    }

    @Test func answeredInTheAppFirst() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        await controller.respond(to: "0", with: .allow)
        #expect(!answers.isOpen("n1"))
        await waitFor { !self.gone.isEmpty }
        #expect(gone == ["n1"])
        await answers.answer("n1", with: .allow)
        #expect(responses == ["0"])
        workspace.terminateAllNow()
    }

    @Test func withdrawnOrChanged() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        answers.track("n2", try await ask(command("1"), in: controller), of: ref)
        engine.sessions.last?.emit(.approvalWithdrawn(id: "0"))
        engine.sessions.last?.emit(.approvalRequested(command("1", "git push --force")))
        await waitFor { self.gone.count == 2 }
        #expect(Set(gone) == ["n1", "n2"])
        await answers.answer("n1", with: .allow)
        await answers.answer("n2", with: .allow)
        #expect(responses.isEmpty)
        #expect(controller.model.pendingApprovals.count == 1)
        workspace.terminateAllNow()
    }

    @Test func theSameRequestOfANewProcessIsAnother() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        await controller.respond(to: "0", with: .allow)
        engine.sessions.last?.emit(finished(.completed))
        await waitFor { !controller.model.isTurnRunning }
        #expect(await controller.suspend())
        await controller.send("again")
        await waitFor { self.engine.sessions.count == 2 }
        engine.sessions.last?.emit(.turnStarted(.user))
        _ = try await ask(command("0"), in: controller)
        #expect(!answers.isOpen("n1"))
        await answers.answer("n1", with: .allow)
        #expect(responses == ["0"])
        #expect(controller.model.pendingApprovals.count == 1)
        workspace.terminateAllNow()
    }

    @Test func otherRequestsStayOpen() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        answers.track("n2", try await ask(command("1"), in: controller), of: ref)
        await answers.answer("n1", with: .allow)
        #expect(answers.isOpen("n2"))
        await controller.respond(to: "1", with: .allow)
        await waitFor { self.gone.contains("n2") }
        #expect(responses == ["0", "1"])
        workspace.terminateAllNow()
    }

    @Test func aSessionThatEndsClosesItsNotices() async throws {
        let (ref, controller) = try await liveSession()
        answers.track("n1", try await ask(command("0"), in: controller), of: ref)
        engine.sessions.last?.emit(.ended(exitCode: 1))
        await waitFor { !self.gone.isEmpty }
        #expect(gone == ["n1"])
        workspace.terminateAllNow()
    }

    @Test func withoutAFolderTheNoticeHoldsTheAdjustedRequest() async throws {
        let (ref, controller) = try await liveSession(hasFolder: false)
        var noticed: ApprovalRequest?
        workspace.onNotice = { if case .waiting(let request) = $0.notice { noticed = request } }
        let pending = try await ask(command("0"), in: controller)
        let request = try #require(noticed)
        #expect(request == pending)
        #expect(request.place == .command)
        answers.track("n1", request, of: ref)
        await answers.answer("n1", with: .allow)
        #expect(responses == ["0"])
        workspace.terminateAllNow()
    }
}
