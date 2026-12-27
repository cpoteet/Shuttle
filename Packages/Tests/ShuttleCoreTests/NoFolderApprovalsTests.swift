import Foundation
import Testing
@testable import ShuttleCore

@Suite struct NoFolderApprovalsTests {
    private static let modes = ["ask", "plan"]
    private static let own = URL(fileURLWithPath: "/nonexistent/Shuttle/No Folder")

    private static func tool(_ toolKind: ToolKind?, summary: String = "x", files: [String] = [],
                             requester: String? = nil) -> ApprovalRequest {
        ApprovalRequest(id: "r", toolCallID: "t",
                        kind: .tool(name: "Tool", summary: summary, detail: "why", sessionRule: "`x *`",
                                    switchMode: ModeSwitch(title: "Allow and go", modeID: "loose")),
                        requester: requester, toolKind: toolKind, files: files)
    }

    private static func adjusted(_ request: ApprovalRequest, own: URL = own) -> ApprovalRequest {
        NoFolderApprovals.adjusted(request, ownFolder: own, modes: modes)
    }

    private static func summary(_ request: ApprovalRequest) -> String? {
        if case .tool(_, let summary, _, _, _) = request.kind { summary } else { nil }
    }

    // MARK: - What is left on a card

    @Test(arguments: [ToolKind.command, .edit, .fetch, .other, nil])
    func noSessionRuleAndNoModeSwitchIsLeft(toolKind: ToolKind?) {
        let result = Self.adjusted(Self.tool(toolKind, files: toolKind == .edit ? ["/elsewhere/a.md"] : []))
        guard case .tool(let name, _, let detail, let sessionRule, let switchMode) = result.kind else {
            Issue.record("not a tool request")
            return
        }
        #expect(name == "Tool" && detail == "why")
        #expect(sessionRule == nil)
        #expect(switchMode == nil)
        #expect(result.id == "r" && result.toolCallID == "t" && result.toolKind == toolKind)
    }

    @Test func thePlaceFollowsTheKindOfRequest() {
        #expect(Self.adjusted(Self.tool(.command)).place == .command)
        #expect(Self.adjusted(Self.tool(.edit, files: ["/elsewhere/a.md"])).place == .file)
        #expect(Self.adjusted(Self.tool(.edit, files: [Self.own.path + "/a.md"])).place == .ownFolder)
        #expect(Self.adjusted(Self.tool(.edit)).place == .file)
        #expect(Self.adjusted(Self.tool(.other)).place == nil)
        #expect(Self.adjusted(Self.tool(nil)).place == nil)
        let child = Self.adjusted(Self.tool(.command, requester: "Atlas"))
        #expect(child.place == .command && child.requester == "Atlas")
    }

    @Test func aChangeKeepsItsLinesAndNamesTheFullPath() {
        let lines = [[DiffLine(kind: .added, text: "a")]]
        let request = ApprovalRequest(id: "r", toolCallID: nil, kind: Self.tool(.edit).kind, toolKind: .edit,
                                      files: ["../a.md", "/x/./b.md"], changes: [
                                          ProposedChange(path: "../a.md", effect: .move(to: "/x/./b.md"), note: "n",
                                                         places: lines),
                                      ])
        #expect(Self.adjusted(request).changes == [
            ProposedChange(path: "/nonexistent/Shuttle/a.md", effect: .move(to: "/x/b.md"), note: "n", places: lines),
        ])
    }

    @Test func aPlanKeepsOnlyApprovalsIntoTheSessionsModes() {
        let ask = ModeSwitch(title: "Approve, ask before edits", modeID: "ask")
        let plan = ApprovalRequest(id: "p", toolCallID: nil, kind: .plan(text: "1. Do it", approvals: [
            ModeSwitch(title: "Approve and use Auto", modeID: "auto"),
            ModeSwitch(title: "Approve and accept edits", modeID: "edits"), ask,
        ]))
        #expect(Self.adjusted(plan).kind == .plan(text: "1. Do it", approvals: [ask]))
        #expect(Self.adjusted(plan).place == nil)
    }

    @Test func questionsStayAsTheyAre() {
        let question = ApprovalRequest(id: "q", toolCallID: nil, kind: .questions([
            AgentQuestion(question: "Where?", header: nil, options: [], allowsMultiple: false),
        ]))
        #expect(Self.adjusted(question) == question)
    }

    // MARK: - Detail

    private static func detail(_ toolKind: ToolKind, summary: String, detail: String, files: [String] = []) -> String? {
        let request = ApprovalRequest(id: "r", toolCallID: "t",
                                      kind: .tool(name: "Tool", summary: summary, detail: detail,
                                                  sessionRule: nil, switchMode: nil),
                                      toolKind: toolKind, files: files)
        if case .tool(_, _, let detail, _, _) = adjusted(request).kind { return detail }
        return nil
    }

    @Test func aDetailThatRepeatsTheSummaryIsLeftOut() {
        let path = "/elsewhere/a.md"
        #expect(Self.detail(.edit, summary: "a.md", detail: path, files: [path]) == nil)
        #expect(Self.detail(.edit, summary: "a.md", detail: " \(path)\n", files: [path]) == nil)
        #expect(Self.detail(.command, summary: "touch a\n", detail: "touch a") == nil)
    }

    @Test func aDetailThatSaysMoreStays() {
        let path = "/elsewhere/a.md"
        #expect(Self.detail(.edit, summary: "a.md", detail: "Outside the folder", files: [path])
            == "Outside the folder")
        #expect(Self.detail(.command, summary: "touch a", detail: "Create an empty file") == "Create an empty file")
    }

    // MARK: - Decisions

    @Test func looserAnswersBecomeAPlainAllow() {
        func adjusted(_ decision: ApprovalDecision) -> ApprovalDecision {
            NoFolderApprovals.adjusted(decision, modes: Self.modes)
        }
        #expect(adjusted(.allowForSession) == .allow)
        #expect(adjusted(.allowAndSetMode("loose")) == .allow)
        #expect(adjusted(.allowAndSetMode("ask")) == .allowAndSetMode("ask"))
        for decision in [ApprovalDecision.allow, .deny(message: nil, interrupt: true),
                         .deny(message: "no", interrupt: false), .answer(["Where?": ["Here"]])] {
            #expect(adjusted(decision) == decision)
        }
    }

    @Test func savingElsewhereIsADenyThatNamesTheFolder() {
        #expect(NoFolderApprovals.save(in: URL(fileURLWithPath: "/Users/me/My Trips", isDirectory: true))
            == .deny(message: "Save it in this folder instead: /Users/me/My Trips", interrupt: false))
    }

    // MARK: - Paths

    @Test func aFileCardShowsEveryFullPath() {
        let result = Self.adjusted(Self.tool(.edit, summary: "a.md, b.md",
                                             files: ["/elsewhere/a.md", "/elsewhere/sub/../b.md", "notes/c.md"]))
        #expect(Self.summary(result) == "/elsewhere/a.md\n/elsewhere/b.md\n\(Self.own.path)/notes/c.md")
        #expect(Self.summary(Self.adjusted(Self.tool(.edit, summary: "File changes"))) == "File changes")
        #expect(Self.summary(Self.adjusted(Self.tool(.command, summary: "touch a", files: []))) == "touch a")
    }

    /// `root/Own` is Shuttle's own folder, `root/Else` another; `link` in Else leads to Own.
    private struct Folders {
        let root: URL
        let own: URL
        let other: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-places-\(UUID().uuidString)")
            own = root.appendingPathComponent("Own")
            other = root.appendingPathComponent("Else")
            for folder in [own.appendingPathComponent("deep"), other] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        func link(_ name: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(atPath: other.path + "/" + name,
                                                       withDestinationPath: destination)
        }

        func place(_ files: String...) -> SavePlace? {
            adjusted(tool(.edit, files: files), own: own).place
        }
    }

    @Test func disguisedPathsStillCountAsOwnFolder() throws {
        let folders = try Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let other = folders.other.path
        try folders.link("link", to: folders.own.path)
        try folders.link("relative", to: "../Own/deep")
        try folders.link("file.md", to: folders.own.path + "/missing/target.md")
        try folders.link("twice", to: "link/deep")
        try folders.link("loop", to: "loop")

        #expect(folders.place("notes.md") == .ownFolder)
        #expect(folders.place("./new/notes.md") == .ownFolder)
        #expect(folders.place(other + "/../Own/notes.md") == .ownFolder)
        #expect(folders.place(other + "/missing/../../Own/notes.md") == .ownFolder)
        #expect(folders.place("../Else/../Own/notes.md") == .ownFolder)
        #expect(folders.place(other + "/link/notes.md") == .ownFolder)
        #expect(folders.place(other + "/link/not/there/yet.md") == .ownFolder)
        #expect(folders.place(other + "/relative/../notes.md") == .ownFolder)
        #expect(folders.place(other + "/twice/notes.md") == .ownFolder)
        #expect(folders.place(other + "/file.md") == .ownFolder)
        #expect(folders.place(other + "/a.md", other + "/link/b.md") == .ownFolder)
        #expect(folders.place(folders.own.path) == .ownFolder)

        #expect(folders.place(other + "/a.md") == .file)
        #expect(folders.place("../Else/a.md") == .file)
        #expect(folders.place(folders.own.path + " 2/a.md") == .file)
        #expect(folders.place(other + "/loop/a.md") == .file)
    }

    /// It has its place already; a new file, also a move's, still needs one.
    @Test func anEditOfFilesThatExistNeedsNoPlace() throws {
        let folders = try Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let there = [folders.other.path + "/a.md", folders.other.path + "/b.md", folders.own.path + "/c.md"]
        for path in there { try Data().write(to: URL(fileURLWithPath: path)) }
        try folders.link("link.md", to: "a.md")

        #expect(folders.place(there[0]) == .existingFile)
        #expect(folders.place(there[0], there[1]) == .existingFile)
        #expect(folders.place(there[2]) == .existingFile)
        #expect(folders.place("c.md") == .existingFile)
        #expect(folders.place(folders.other.path + "/link.md") == .existingFile)

        #expect(folders.place(there[0], folders.other.path + "/new.md") == .file)
        #expect(folders.place(there[0], folders.own.path + "/new.md") == .ownFolder)
        #expect(folders.place(folders.other.path) == .file)
    }

    @Test func theOwnFolderMayBeALinkItself() throws {
        let folders = try Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        try folders.link("link", to: folders.own.path)
        let linked = folders.other.appendingPathComponent("link")
        #expect(Self.adjusted(Self.tool(.edit, files: [folders.own.path + "/a.md"]), own: linked).place == .ownFolder)
    }

    @Test func caseCountsOnlyWhereTheVolumeSaysSo() throws {
        let folders = try Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        let volume = try folders.root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let isCaseSensitive = volume.volumeSupportsCaseSensitiveNames == true
        let shouted = folders.root.path + "/OWN/notes.md"
        #expect(folders.place(shouted) == (isCaseSensitive ? .file : .ownFolder))
        try FileManager.default.removeItem(at: folders.own)
        #expect(folders.place(shouted) == (isCaseSensitive ? .file : .ownFolder))
    }
}
