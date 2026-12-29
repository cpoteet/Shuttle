import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

final class ClaudeDesktopSessionsTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleDesktopSessionsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var folder: URL { root.appending(path: "account/organization", directoryHint: .isDirectory) }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ local: String) -> URL { folder.appending(path: "\(local).json") }

    private func write(_ json: String, _ local: String, at date: Date = Date(timeIntervalSince1970: 1000)) throws {
        try Data(json.utf8).write(to: file(local))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file(local).path)
    }

    private func write(_ local: String, cli: String?, title: String = "Title", seen: Int? = nil, parent: String? = nil,
                       isSideChat: Bool? = nil, at date: Date = Date(timeIntervalSince1970: 1000)) throws {
        var fields = [#""sessionId":"\#(local)""#]
        if let cli { fields.append(#""cliSessionId":"\#(cli)""#) }
        if let seen { fields.append(#""lastFocusedAt":\#(seen)"#) }
        fields.append(#""title":"\#(title)""#)
        if let parent {
            let mark = isSideChat.map { #","btw":\#($0)"# } ?? ""
            fields.append(#""spawnedFrom":{"sessionId":"\#(parent)","sideSession":true\#(mark)}"#)
        }
        try write("{\(fields.joined(separator: ","))}", local, at: date)
    }

    @Test func linksGoByTheIDsTheAgentKnows() throws {
        try write("local_parent", cli: "p")
        try write("local_child", cli: "c", parent: "local_parent")
        try write("local_chat", cli: "b", parent: "local_parent", isSideChat: true)
        try write("local_orphan", cli: "o", parent: "local_gone")
        try write("local_starting", cli: nil, parent: "local_parent")
        try write("local_early", cli: "e", parent: "local_starting")
        #expect(ClaudeDesktopSessions(root: root).records().links == [
            "c": SessionLink(parentID: "p"), "b": SessionLink(parentID: "p", isSideChat: true),
        ])
    }

    @Test func theLastLookIsInMilliseconds() throws {
        try write("local_a", cli: "a", seen: 1_766_000_123_500)
        try write("local_b", cli: "b")
        let seen = ClaudeDesktopSessions(root: root).records().seenAt
        #expect(seen == ["a": Date(timeIntervalSince1970: 1_766_000_123.5)])
    }

    /// Settings of the tools and messages in the files use the same names.
    @Test func onlyTheFilesOwnFieldsCount() throws {
        try write(#"""
            { "tools": [{"title": "Not this", "spawnedFrom": {"sessionId": "local_parent"}}, "]}\"", "\\"],
              "text": "\"title\":\"Nor this\",\"cliSessionId\":\"x\"",
              "sessionId": "local_a", "cliSessionId" : "a", "isArchived": false, "none": null,
              "title": "Caf\u00e9 \"one\"" , "size": -1.5e3 }
            """#, "local_a")
        try write("local_parent", cli: "p")
        let sessions = ClaudeDesktopSessions(root: root)
        #expect(sessions.records().links.isEmpty)
        let found = try #require(sessions.sessionID(forLocal: "local_a"))
        #expect(found.id == "a")
        #expect(found.title == "Café \"one\"")
    }

    @Test(arguments: ["", "[]", "nonsense", #"{"cliSessionId":"c""#, #"{"cliSessionId":"c","title":"#,
                      #"{"cliSessionId":7,"spawnedFrom":"local_parent"}"#, #"{"cliSessionId":"c","spawnedFrom":{}}"#])
    func aFileItCannotReadLinksNothing(json: String) throws {
        try write("local_parent", cli: "p")
        try write(json, "local_c")
        let records = ClaudeDesktopSessions(root: root).records()
        #expect(records.links.isEmpty)
    }

    @Test func aMissingFolderHasNoRecords() {
        let sessions = ClaudeDesktopSessions(root: root.appending(path: "none"))
        #expect(sessions.records() == CompanionRecords())
        #expect(sessions.sessionID(forLocal: "local_a") == nil)
    }

    @Test func aFileIsReadAgainOnlyWhenItsDateOrSizeChanges() throws {
        let later = Date(timeIntervalSince1970: 2000)
        try write("local_p", cli: "p")
        try write("local_q", cli: "q")
        try write("local_c", cli: "c", parent: "local_p")
        let sessions = ClaudeDesktopSessions(root: root)
        #expect(sessions.records().links == ["c": SessionLink(parentID: "p")])
        #expect(sessions.filesRead == 3)
        #expect(sessions.records().links == ["c": SessionLink(parentID: "p")])
        #expect(sessions.filesRead == 3)

        try write("local_c", cli: "c", parent: "local_q", at: later)
        #expect(sessions.records().links == ["c": SessionLink(parentID: "q")])
        #expect(sessions.filesRead == 4)

        try FileManager.default.removeItem(at: file("local_c"))
        #expect(sessions.records().links.isEmpty)
        #expect(sessions.filesRead == 4)
    }

    /// The desktop app may be writing it.
    @Test func aHalfWrittenFileKeepsWhatItSaid() throws {
        try write("local_p", cli: "p")
        try write("local_c", cli: "c", parent: "local_p")
        let sessions = ClaudeDesktopSessions(root: root)
        _ = sessions.records()
        try write(#"{"sessionId":"local_c","cliSess"#, "local_c", at: Date(timeIntervalSince1970: 2000))
        #expect(sessions.records().links == ["c": SessionLink(parentID: "p")])
        try write("local_c", cli: "c", at: Date(timeIntervalSince1970: 3000))
        #expect(sessions.records().links.isEmpty)
    }

    @Test func oneSessionIsFoundWithoutReadingTheOthers() throws {
        for index in 0..<5 { try write("local_\(index)", cli: "\(index)", title: "Session \(index)") }
        try write("local_new", cli: nil)
        let sessions = ClaudeDesktopSessions(root: root)
        let found = try #require(sessions.sessionID(forLocal: "local_3"))
        #expect(found.id == "3" && found.title == "Session 3")
        #expect(sessions.filesRead == 1)
        #expect(sessions.sessionID(forLocal: "local_new") == nil)
        #expect(sessions.sessionID(forLocal: "local_none") == nil)
        #expect(sessions.sessionID(forLocal: "../organization/local_3") == nil)
        #expect(sessions.records().links.isEmpty)
        #expect(sessions.sessionID(forLocal: "local_3")?.id == "3")
        #expect(sessions.filesRead == 6)
    }

    @Test func theEngineReadsItsOwnRoot() async throws {
        try write("local_parent", cli: "p")
        try write("local_child", cli: "c", parent: "local_parent")
        let engine = ClaudeEngine(projectsRoot: root, tasksRoot: root, desktopSessionsRoot: root)
        #expect(await engine.companionRecords().links == ["c": SessionLink(parentID: "p")])
    }

    @Test func theNextLaunchReadsOnlyWhatChanged() throws {
        for index in 0..<25 { try write("local_\(index)", cli: "\(index)", parent: index == 0 ? nil : "local_0") }
        let cache = root.appending(path: "cache/desktop-sessions.json")
        let links = ClaudeDesktopSessions(root: root, cache: cache).records().links
        #expect(links.count == 24)
        let mode = try FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        try write("local_3", cli: "3", at: Date(timeIntervalSince1970: 2000))
        let next = ClaudeDesktopSessions(root: root, cache: cache)
        #expect(next.records().links == links.filter { $0.key != "3" })
        #expect(next.filesRead == 1)

        try Data("nonsense".utf8).write(to: cache)
        let unreadable = ClaudeDesktopSessions(root: root, cache: cache)
        #expect(unreadable.records().links.count == 23)
        #expect(unreadable.filesRead == 25)
    }

    @Test func callersAtOnceReadTheFilesOnce() async throws {
        for index in 0..<25 { try write("local_\(index)", cli: "\(index)") }
        let sessions = ClaudeDesktopSessions(root: root)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { _ = sessions.records() } }
        }
        #expect(sessions.filesRead == 25)
    }

    @Test func aFileThatCouldNotBeReadIsReadAtTheNextLaunch() throws {
        for index in 0..<25 { try write("local_\(index)", cli: "\(index)", seen: 1000) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file("local_7").path)
        let cache = root.appending(path: "cache/desktop-sessions.json")
        #expect(ClaudeDesktopSessions(root: root, cache: cache).records().seenAt.count == 24)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file("local_7").path)
        let next = ClaudeDesktopSessions(root: root, cache: cache)
        #expect(next.records().seenAt.count == 25)
        #expect(next.filesRead == 1)
    }

    @Test func aDeletedSessionLeavesTheCache() throws {
        for index in 0..<25 { try write("local_\(index)", cli: "\(index)", title: "Name \(index).") }
        let cache = root.appending(path: "cache/desktop-sessions.json")
        _ = ClaudeDesktopSessions(root: root, cache: cache).records()
        #expect(try String(contentsOf: cache, encoding: .utf8).contains("Name 7."))
        try FileManager.default.removeItem(at: file("local_7"))
        _ = ClaudeDesktopSessions(root: root, cache: cache).records()
        #expect(try !String(contentsOf: cache, encoding: .utf8).contains("Name 7."))
    }
}
