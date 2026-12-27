import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

/// Lists and tells what it is given; each reading waits at `gate`.
private final class SearchedEngine: AgentEngine {
    private struct State {
        var listed: [SessionSummary] = []
        var texts: [String: [String]] = [:]
        var unreadable: Set<String> = []
        var failsLists = false
        var read: [String] = []
        var reading = 0
        var mostAtOnce = 0
    }

    let descriptor: EngineDescriptor
    let gate = Gate()
    private let state = Mutex(State())

    init(_ name: String = "One") {
        descriptor = EngineDescriptor(
            id: EngineID(rawValue: name.lowercased()), displayName: name, cliName: name,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                             attachmentKinds: [], addsFoldersInPlace: false),
            bundledCatalog: .empty)
    }

    var read: [String] { state.withLock { $0.read } }
    var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }
    func forgetReadings() { state.withLock { $0.read = [] } }
    func failLists(_ fails: Bool) { state.withLock { $0.failsLists = fails } }
    func setUnreadable(_ ids: Set<String>) { state.withLock { $0.unreadable = ids } }

    func save(_ id: String, _ texts: String..., title: String = "Untitled", at seconds: TimeInterval, in folder: URL) {
        state.withLock { state in
            state.listed.removeAll { $0.id == id && $0.folder == folder }
            state.listed.append(SessionSummary(id: id, engine: descriptor.id, folder: folder, title: title,
                                               updatedAt: Date(timeIntervalSince1970: seconds)))
            state.texts[id] = texts
        }
    }

    func remove(_ id: String) { state.withLock { $0.listed.removeAll { $0.id == id } } }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        try state.withLock { state in
            if state.failsLists { throw CancellationError() }
            return state.listed.filter { folders.contains($0.folder) }
        }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        state.withLock { state in
            state.read.append(sessionID)
            state.reading += 1
            state.mostAtOnce = max(state.mostAtOnce, state.reading)
        }
        await gate.pass()
        return try state.withLock { state in
            state.reading -= 1
            if state.unreadable.contains(sessionID) { throw CancellationError() }
            return (state.texts[sessionID] ?? []).enumerated().map {
                .event(.assistantText(messageID: "\(sessionID)\($0)", text: $1))
            }
        }
    }

    func availability() async -> EngineAvailability { .missing(cliName: "one") }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw CancellationError() }
    func deleteSession(_ sessionID: String, in folder: URL) async throws { remove(sessionID) }
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

@MainActor
final class SessionSearchTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "SessionSearchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-search/a", isDirectory: true)
    private let engine = SearchedEngine()
    private let time = StatusClock()
    private var workspace: Workspace!
    private var project: Project!
    private var search: SessionSearch!

    init() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        time.set(200_000)
        make([engine])
    }

    deinit { try? FileManager.default.removeItem(at: storage) }

    private func make(_ engines: [SearchedEngine], file: URL? = nil) {
        workspace = Workspace(engines: engines, storage: storage)
        project = workspace.addProject(folder)
        search = SessionSearch(workspace: workspace, file: file ?? storage.appending(path: "search.sqlite"),
                               now: { [time] in time.date })
    }

    private func save(_ id: String, _ texts: String..., title: String = "Untitled", at seconds: TimeInterval = 1_000) {
        engine.save(id, texts.joined(separator: " "), title: title, at: seconds, in: folder)
    }

    private func open() async {
        await workspace.refresh()
        search.opened()
        await search.updated()
    }

    private func find(_ query: String) async -> [String] {
        search.query = query
        await search.searched()
        return search.results.map(\.session.ref.sessionID)
    }

    private func wait(until isTrue: () -> Bool) async {
        for _ in 0..<500 where !isTrue() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(isTrue())
    }

    // MARK: - Reading

    @Test func nothingIsReadBeforeTheWindowOpens() async {
        save("a", "The approval card")
        await workspace.refresh()
        #expect(engine.read.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storage.appending(path: "search.sqlite").path))
        await open()
        #expect(engine.read == ["a"])
        #expect(await find("card") == ["a"])
    }

    @Test func fourAreReadAtATimeNewestFirst() async {
        for index in 0..<10 { save("s\(index)", "Text", at: TimeInterval(index)) }
        engine.gate.hold()
        await workspace.refresh()
        search.opened()
        await wait { engine.read.count == 4 }
        #expect(Set(engine.read) == ["s9", "s8", "s7", "s6"])
        #expect(search.progress == SearchProgress(read: 0, of: 10))
        engine.gate.release()
        await search.updated()
        #expect(engine.read.count == 10 && engine.mostAtOnce == 4)
        #expect(search.progress == nil)
    }

    @Test func onlyWhatChangedIsReadAgain() async {
        save("a", "First", at: 1_000)
        save("b", "Second", at: 2_000)
        await open()
        search.closed()
        engine.forgetReadings()
        save("a", "Changed", at: 3_000)
        await open()
        #expect(engine.read == ["a"])
        #expect(await find("first").isEmpty)
        #expect(await find("changed") == ["a"])
        #expect(await find("second") == ["b"])
    }

    @Test func aSessionReadWhileItIsWrittenIsReadAgain() async {
        save("a", "First", at: 100_000)
        time.set(100_000.9)
        await open()
        #expect(await find("first") == ["a"])
        search.closed()
        engine.forgetReadings()
        time.set(100_060)
        await open()
        #expect(engine.read == ["a"])
        search.closed()
        engine.forgetReadings()
        await open()
        #expect(engine.read.isEmpty)
    }

    @Test func closingStopsAfterThoseInHand() async {
        for index in 0..<10 { save("s\(index)", "Text", at: TimeInterval(index)) }
        engine.gate.hold()
        await workspace.refresh()
        search.opened()
        await wait { engine.read.count == 4 }
        search.closed()
        engine.gate.release()
        await search.updated()
        #expect(engine.read.count == 4)
        #expect(search.progress == nil)
        engine.forgetReadings()
        await open()
        #expect(engine.read.count == 6, "what was in hand is kept")
    }

    @Test func aSessionThatCannotBeReadIsFoundByItsTitleAndTriedAgain() async {
        save("a", "The approval card", title: "Rising cards")
        engine.setUnreadable(["a"])
        await open()
        #expect(await find("approval").isEmpty)
        #expect(await find("rising") == ["a"])
        search.closed()
        engine.setUnreadable([])
        await open()
        #expect(await find("approval") == ["a"])
    }

    @Test func aListThatFailsDropsNothing() async {
        save("a", "The approval card")
        await open()
        search.closed()
        make([engine])
        engine.failLists(true)
        await workspace.refresh()
        search.opened()
        await wait { search.isOpen }
        try? await Task.sleep(for: .milliseconds(50))
        search.closed()
        engine.failLists(false)
        engine.forgetReadings()
        await open()
        #expect(engine.read.isEmpty, "its text was still there")
        #expect(await find("card") == ["a"])
    }

    @Test func aListThatComesLateIsReadThen() async {
        save("a", "The approval card")
        search.opened()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(engine.read.isEmpty)
        await workspace.refresh()
        await search.updated()
        #expect(await find("card") == ["a"])
    }

    /// As right after launch, when everything was read the time before.
    @Test func aListThatComesLateShowsWhatIsIndexedAlready() async {
        save("a", "The approval card")
        await open()
        search.closed()
        make([engine])
        engine.forgetReadings()
        search.query = "card"
        search.opened()
        await search.searched()
        #expect(search.results.isEmpty)
        await workspace.refresh()
        await search.updated()
        #expect(engine.read.isEmpty)
        #expect(search.results.map(\.session.ref.sessionID) == ["a"])
    }

    @Test func aDeletedSessionGoes() async throws {
        save("a", "The approval card")
        save("b", "Another card")
        await open()
        search.closed()
        engine.remove("a")
        await open()
        #expect(await find("card") == ["b"])
        let index = try SearchIndex(file: storage.appending(path: "search.sqlite"))
        #expect(try await index.stamps().keys.map(\.sessionID) == ["b"])
    }

    // MARK: - Results

    @Test func titlesComeFirstThenTheNewest() async {
        save("old title", "x", title: "The card", at: 1_000)
        save("new title", "x", title: "A card", at: 2_000)
        save("old text", "a card", at: 3_000)
        save("new text", "a card", at: 4_000)
        await open()
        #expect(await find("card") == ["new title", "old title", "new text", "old text"])
        #expect(search.results[0].titleMarks == [2..<6])
        #expect(search.results[0].hit == nil)
        #expect(search.results[2].hit?.snippet == "a card")
        #expect(search.results[2].agent == "One" && search.results[2].folder == project.name)
    }

    @Test func anEmptyFieldShowsTheMostRecentAndSignsAloneNothing() async {
        save("a", "x", at: 1_000)
        save("b", "x", at: 2_000)
        await open()
        #expect(await find("") == ["b", "a"])
        #expect(await find("  ") == ["b", "a"])
        #expect(await find("*").isEmpty)
    }

    @Test func atMostFifty() async {
        for index in 0..<60 { save("s\(index)", "card", at: TimeInterval(index)) }
        await open()
        #expect(await find("card").count == 50)
        #expect(search.total == 60)
    }

    @Test func aSessionInTwoProjectsShowsOnce() async {
        let other = URL(fileURLWithPath: "/tmp/shuttle-search/b", isDirectory: true)
        _ = workspace.addProject(other)
        save("a", "The card")
        engine.save("a", "The card", at: 1_000, in: other)
        await open()
        #expect(engine.read == ["a"])
        #expect(await find("card") == ["a"])
    }

    @Test func theFirstIsChosenAndStaysChosenAsMoreCome() async {
        save("old", "a card", at: 1_000)
        await open()
        _ = await find("card")
        #expect(search.chosen?.sessionID == "old")
        search.closed()
        save("new", "a card", at: 2_000)
        engine.gate.hold()
        await workspace.refresh()
        search.opened()
        await search.searched()
        #expect(search.chosen?.sessionID == "old")
        engine.gate.release()
        await search.updated()
        #expect(search.results.map(\.session.ref.sessionID) == ["new", "old"])
        #expect(search.chosen?.sessionID == "old")
        #expect(await find("car") == ["new", "old"])
        #expect(search.chosen?.sessionID == "new", "a new search starts at the top")
    }

    /// Readings bring results of their own while something is typed.
    @Test func aNewSearchStartsAtTheTopAlsoWhenMoreResultsComeFirst() async {
        for index in 0..<3 { save("s\(index)", "card", at: TimeInterval(index)) }
        await open()
        _ = await find("card")
        search.move(by: 2)
        #expect(search.chosen?.sessionID == "s0")
        search.query = "car"
        search.find()
        await search.searched()
        #expect(search.chosen?.sessionID == "s2")
    }

    @Test func movingGoesRound() async {
        for index in 0..<3 { save("s\(index)", "card", at: TimeInterval(index)) }
        await open()
        _ = await find("card")
        search.move(by: 1)
        #expect(search.chosen?.sessionID == "s1")
        search.move(by: -2)
        #expect(search.chosen?.sessionID == "s0")
        search.move(by: 1)
        #expect(search.chosen?.sessionID == "s2")
    }

    // MARK: - Opening

    @Test func openingGoesToTheMessage() async {
        save("a", "The approval card", at: 1_000)
        await open()
        search.query = "approval"
        #expect(await search.openChosen(), "it waits for what was typed last")
        #expect(workspace.selection?.sessionID == "a")
        #expect(workspace.threadTarget?.itemID == "assistant-a0")
    }

    /// The results on screen may still be the last query's.
    @Test func aClickOpensTheRowThatWasClicked() async throws {
        save("a", "The approval card", at: 1_000)
        save("b", "Another card", at: 2_000)
        await open()
        _ = await find("card")
        let clicked = try #require(search.results.last)
        search.query = "another"
        search.open(clicked)
        #expect(workspace.selection?.sessionID == "a")
        #expect(workspace.threadTarget?.itemID == "assistant-a0")
    }

    @Test func aTitleAloneOpensTheSessionAsUsual() async {
        save("a", "x", title: "The card")
        await open()
        _ = await find("card")
        #expect(await search.openChosen())
        #expect(workspace.selection?.sessionID == "a" && workspace.threadTarget == nil)
    }

    @Test func nothingFoundOpensNothing() async {
        save("a", "x")
        await open()
        search.query = "card"
        #expect(await search.openChosen() == false)
        #expect(workspace.selection == nil)
    }

    @Test func withoutAnIndexTitlesStillWork() async {
        make([engine], file: URL(fileURLWithPath: "/nonexistent/search.sqlite"))
        save("a", "The approval card", title: "Rising")
        await workspace.refresh()
        search.opened()
        await search.updated()
        #expect(await find("rising") == ["a"])
        #expect(await find("approval").isEmpty)
        #expect(search.isTitlesOnly)
    }
}
