import Foundation

public struct SearchProgress: Equatable, Sendable {
    public let read: Int
    public let of: Int

    public init(read: Int, of: Int) {
        self.read = read
        self.of = of
    }
}

public struct SearchResult: Equatable, Sendable, Identifiable {
    public let session: SidebarSession
    public let folder: String
    public let agent: String
    /// Where the words are in the title, by character; empty unless all are there.
    public let titleMarks: [Range<Int>]
    /// nil when only the title has the words.
    public let hit: SearchHit?

    public var id: SessionRef { session.ref }

    public init(session: SidebarSession, folder: String, agent: String, titleMarks: [Range<Int>], hit: SearchHit?) {
        self.session = session
        self.folder = folder
        self.agent = agent
        self.titleMarks = titleMarks
        self.hit = hit
    }
}

// See docs/notes/implementation-notes.md#search
/// What the search window shows. It works only while that is open.
@MainActor @Observable
public final class SessionSearch {
    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            startsOver = true
            find()
        }
    }
    public private(set) var results: [SearchResult] = []
    /// How many sessions were found, those past the results' limit included.
    public private(set) var total = 0
    public private(set) var chosen: SessionRef?
    /// Set while sessions are being read.
    public private(set) var progress: SearchProgress?
    /// The index can't be used.
    public private(set) var isTitlesOnly = false
    public private(set) var isOpen = false
    /// The query `results` belong to; nil before the first answer.
    public private(set) var answeredQuery: String?
    /// How often it was asked for while open already.
    public private(set) var selectRequests = 0

    @ObservationIgnored private let workspace: Workspace
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var index: Task<SearchIndex?, Never>?
    @ObservationIgnored private var updating: Task<Void, Never>?
    @ObservationIgnored private var finding: Task<Void, Never>?
    @ObservationIgnored private var findCount = 0
    /// The query changed and no answer to it was shown yet.
    @ObservationIgnored private var startsOver = false

    private static let limit = 50
    private static let readsAtOnce = 4
    /// An agent may still be writing in the second its session was last changed.
    private static let settleTime: TimeInterval = 2
    private static let refreshInterval = Duration.milliseconds(150)
    private static let listInterval = Duration.milliseconds(500)

    /// `file` is made when it is first needed.
    public init(workspace: Workspace, file: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.workspace = workspace
        self.file = file
        self.now = now
    }

    public func opened() {
        guard !isOpen else {
            selectRequests += 1
            return
        }
        isOpen = true
        isTitlesOnly = false
        let file = file
        let index = Task { await Self.index(at: file) }
        self.index = index
        let earlier = updating
        updating = Task {
            await earlier?.value
            guard let index = await index.value else {
                isTitlesOnly = isOpen
                return
            }
            await update(index)
        }
        startsOver = true
        find()
    }

    /// Sessions being read are still kept.
    public func closed() {
        isOpen = false
        updating?.cancel()
        finding?.cancel()
        findCount += 1
        index = nil
        progress = nil
        results = []
        total = 0
        chosen = nil
        answeredQuery = nil
    }

    public func move(by step: Int) {
        guard !results.isEmpty else { return }
        let place = results.firstIndex { $0.id == chosen } ?? 0
        chosen = results[((place + step) % results.count + results.count) % results.count].id
    }

    /// Waits for the results of what was typed last; false when there is nothing to open.
    public func openChosen() async -> Bool {
        await searched()
        guard isOpen, let result = results.first(where: { $0.id == chosen }) else { return false }
        open(result)
        return true
    }

    public func open(_ result: SearchResult) {
        if let hit = result.hit { workspace.open(result.id, at: hit.itemID) } else { workspace.open(result.id) }
    }

    func updated() async { await updating?.value }

    func searched() async {
        while let finding {
            await finding.value
            if finding == self.finding { return }
        }
    }

    // MARK: - Finding

    func find() {
        guard isOpen else { return }
        findCount += 1
        let count = findCount
        let query = query
        let index = index
        finding?.cancel()
        finding = Task {
            let words = SearchWords(query)
            var hits: [SearchHit] = []
            if !words.isEmpty, let index = await index?.value {
                do { hits = try await index.find(words) } catch { isTitlesOnly = isOpen }
            }
            guard count == findCount else { return }
            show(hits, for: words, isBlank: query.allSatisfy(\.isWhitespace))
            answeredQuery = query
        }
    }

    private func show(_ hits: [SearchHit], for words: SearchWords, isBlank: Bool) {
        let hits = Dictionary(hits.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var titled: [SearchResult] = []
        var others: [SearchResult] = []
        for (key, session, folder) in listed() {
            let marks = words.marks(in: session.title)
            let hit = hits[key]
            guard isBlank || marks != nil || hit != nil else { continue }
            let result = SearchResult(session: session, folder: folder, agent: workspace.agentName(of: key.engine),
                                      titleMarks: marks ?? [], hit: hit)
            if marks == nil { others.append(result) } else { titled.append(result) }
        }
        let all = titled + others
        total = all.count
        let shown = Array(all.prefix(Self.limit))
        if shown != results { results = shown }
        if startsOver || !shown.contains(where: { $0.id == chosen }) { chosen = shown.first?.id }
        startsOver = false
    }

    /// Each session once, newest first.
    private func listed() -> [(key: SearchKey, session: SidebarSession, folder: String)] {
        var seen: Set<SearchKey> = []
        return workspace.sections.flatMap { section in
            (workspace.sessions[section.id] ?? []).map { (workspace.searchKey(of: $0.ref), $0, section.label) }
        }
        .filter { seen.insert($0.0).inserted }
        .sorted { $0.1.updatedAt > $1.1.updatedAt }
    }

    // MARK: - Keeping the index current

    @concurrent
    private nonisolated static func index(at file: URL) async -> SearchIndex? { try? SearchIndex(file: file) }

    private func update(_ index: SearchIndex) async {
        var waiting = workspace.searchedEngines
        while !Task.isCancelled {
            let answered = waiting.filter { workspace.listedForSearch($0) != nil }
            if !answered.isEmpty {
                await update(index, engines: answered)
                waiting.removeAll(where: answered.contains)
            }
            guard !waiting.isEmpty else { return }
            try? await Task.sleep(for: Self.listInterval)
        }
    }

    private func update(_ index: SearchIndex, engines: [EngineID]) async {
        var sessions: [SearchKey: SessionSummary] = [:]
        for summary in engines.flatMap({ workspace.listedForSearch($0) ?? [] }) {
            sessions[SearchKey(engine: summary.engine, sessionID: summary.id)] = summary
        }
        let stamps: [SearchKey: Date]
        do {
            stamps = try await index.stamps()
            try await index.drop(try await index.keys().filter { engines.contains($0.engine) && sessions[$0] == nil })
        } catch {
            isTitlesOnly = isOpen
            return
        }
        let changed = sessions.filter { stamps[$0.key] != $0.value.updatedAt }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
            .compactMap { key, summary in workspace.engine(key.engine).map { (key, summary, $0) } }
        guard !Task.isCancelled else { return }
        // The sessions may have been listed only now, after the first search.
        find()
        guard !changed.isEmpty else { return await searched() }
        progress = SearchProgress(read: 0, of: changed.count)
        var lastShown = ContinuousClock.now
        await withTaskGroup(of: Void.self) { [now, settleTime = Self.settleTime] group in
            var left = changed.makeIterator()
            func readNext() {
                guard !Task.isCancelled, let (key, summary, engine) = left.next() else { return }
                group.addTask {
                    let isSettled = now().timeIntervalSince(summary.updatedAt) >= settleTime
                    guard let entries = try? await engine.history(of: summary.id, in: summary.folder) else { return }
                    try? await index.replace(key, stamp: isSettled ? summary.updatedAt : nil,
                                             passages: SearchPassage.all(in: entries))
                }
            }
            for _ in 0..<Self.readsAtOnce { readNext() }
            var read = 0
            while await group.next() != nil {
                read += 1
                readNext()
                guard !Task.isCancelled else { continue }
                progress = SearchProgress(read: read, of: changed.count)
                if lastShown.duration(to: .now) > Self.refreshInterval {
                    lastShown = .now
                    find()
                }
            }
        }
        guard !Task.isCancelled else { return }
        progress = nil
        find()
        await searched()
    }
}

extension Workspace {
    var searchedEngines: [EngineID] { engineOrder }

    func engine(_ id: EngineID) -> (any AgentEngine)? { engines[id] }

    func agentName(of id: EngineID) -> String { engines[id]?.descriptor.displayName ?? id.rawValue }

    func searchKey(of ref: SessionRef) -> SearchKey {
        SearchKey(engine: ref.engine, sessionID: agentSessionID(of: ref))
    }

    /// What the agent last listed for every section; nil until it has answered for each.
    func listedForSearch(_ engine: EngineID) -> [SessionSummary]? {
        var listed: [SessionSummary] = []
        for section in sections {
            guard let summaries = summaries[ListingKey(project: section.id, engine: engine)] else { return nil }
            listed += summaries
        }
        return listed
    }
}
