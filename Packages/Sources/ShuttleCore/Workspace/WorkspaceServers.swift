import Foundation

/// The servers the agents could have, by folder, as last read.
struct ToolServerReadings {
    struct Place: Hashable {
        let engine: EngineID
        let folder: String
    }

    var known: ToolServerStore.Readings
    var underWay: [Place: Task<Void, Never>] = [:]
}

/// A sign-in that hasn't worked yet.
public enum ServerSignIn: Sendable, Equatable {
    case waiting
    case failed(String?)
}

// See docs/notes/implementation-notes.md#tool-servers
extension Workspace {
    // MARK: - What new sessions start with

    /// Where new sessions depart from the servers' own rules.
    public func serverDefaults(for engine: EngineID) -> ToolServerChoices {
        newSessionServers[engine.rawValue] ?? ToolServerChoices()
    }

    public func setServerDefault(_ server: ToolServer, on: Bool, for engine: EngineID) {
        var choices = serverDefaults(for: engine)
        choices.set(server, on: on)
        guard server.canSwitch, choices != serverDefaults(for: engine) else { return }
        newSessionServers[engine.rawValue] = choices == ToolServerChoices() ? nil : choices
        save()
    }

    // MARK: - The list

    /// As last read, also in an earlier run; nil when it never was. A nil folder is that of sessions without one.
    public func toolServers(of engine: EngineID, in folder: URL?) -> ToolServerList? {
        _ = serverListVersion
        let place = place(engine, folder)
        return serverReadings.known[engine.rawValue]?[place.folder]?.list
    }

    /// The latest reading failed and there is no earlier one to show.
    public func toolServersAreUnread(of engine: EngineID, in folder: URL?) -> Bool {
        unreadServerLists.contains(place(engine, folder))
    }

    public var toolServerIconFolder: URL {
        toolServerStore.file.deletingLastPathComponent().appending(path: "tool-server-icons", directoryHint: .isDirectory)
    }

    /// The file a line goes in to keep the account's servers out of Terminal; nil when that can't be offered.
    public func terminalStartupFile(of engine: EngineID) -> URL? { engines[engine]?.terminalStartupFile() }

    /// Changes the agent's own settings; the reason when it couldn't.
    public func turnOnAccountServers(of engine: EngineID, exceptInTerminal: Bool = false) async -> String? {
        var problem: String?
        do {
            try await engines[engine]?.turnOnAccountServers(exceptInTerminal: exceptInTerminal)
        } catch {
            problem = error.localizedDescription
        }
        // One under way may have seen the settings as they were.
        for (place, reading) in serverReadings.underWay where place.engine == engine { await reading.value }
        forgetToolServerAge(of: engine)
        await refreshToolServers(of: engine, in: nil)
        return toolServers(of: engine, in: nil)?.accountServersAreOff == true ? problem : nil
    }

    /// The next look at a list reads it again.
    func forgetToolServerAge(of engine: EngineID) {
        for folder in (serverReadings.known[engine.rawValue] ?? [:]).keys {
            serverReadings.known[engine.rawValue]?[folder]?.readAt = .distantPast
        }
    }

    /// Returns once read; nothing is asked while the last reading is fresh.
    public func refreshToolServers(of engine: EngineID, in folder: URL?) async {
        let place = place(engine, folder)
        if let reading = serverReadings.underWay[place] { return await reading.value }
        let last = serverReadings.known[engine.rawValue]?[place.folder]?.readAt
        if let last, (0..<Self.serverListLifetime).contains(now().timeIntervalSince(last)) { return }
        guard let agent = engines[engine] else { return }
        if folder == nil {
            try? FileManager.default.createDirectory(at: noFolder.folder, withIntermediateDirectories: true)
        }
        let folder = folder ?? noFolder.folder
        let reading = Task { [weak self] in
            let list = try? await agent.toolServers(in: folder)
            self?.noteServers(list, at: place)
        }
        serverReadings.underWay[place] = reading
        await reading.value
    }

    private func noteServers(_ list: ToolServerList?, at place: ToolServerReadings.Place) {
        serverReadings.underWay[place] = nil
        guard let list else {
            if serverReadings.known[place.engine.rawValue]?[place.folder] == nil { unreadServerLists.insert(place) }
            return
        }
        unreadServerLists.remove(place)
        var kept = list
        let earlier = serverReadings.known[place.engine.rawValue]?[place.folder]?.list.servers ?? []
        kept.servers = Self.refined(list.servers, by: earlier)
        store(ToolServerReading(list: kept, readAt: now()), at: place)
    }

    private func store(_ reading: ToolServerReading, at place: ToolServerReadings.Place) {
        serverReadings.known[place.engine.rawValue, default: [:]][place.folder] = reading
        serverListVersion += 1
        toolServerStore.save(serverReadings.known)
    }

    /// Only a session that has run knows what a server's instructions take, so the higher estimate is the fuller one.
    private static func refined(_ servers: [ToolServer], by others: [ToolServer]) -> [ToolServer] {
        let others = Dictionary(others.map { ($0.id, $0) }) { $1 }
        return servers.map { server in
            guard let other = others[server.id], other.toolCount == server.toolCount,
                  let own = server.estimatedTokens, let more = other.estimatedTokens, more > own else { return server }
            var refined = server
            refined.estimatedTokens = more
            return refined
        }
    }

    private func place(_ engine: EngineID, _ folder: URL?) -> ToolServerReadings.Place {
        ToolServerReadings.Place(engine: engine, folder: FolderPath.key(folder ?? noFolder.folder))
    }

    private static let serverListLifetime: TimeInterval = 600

    // MARK: - In one session

    /// The servers known to be off, so an agent that has to be told can be.
    func offToolServers(for engine: EngineID, _ request: SessionRequest) -> Set<String> {
        let servers = toolServers(of: engine, in: request.folder)?.servers ?? []
        return Set(servers.filter { !$0.isOn(in: request.toolServers) }.map(\.id))
    }

    /// What the session's process has now; nil without one, or when the agent can't say.
    public func liveToolServers(of ref: SessionRef) async -> [ToolServer]? {
        guard let controller = hostedController(for: ref), let live = await controller.liveToolServers() else { return nil }
        let place = place(ref.engine, controller.request.folder)
        if var reading = serverReadings.known[ref.engine.rawValue]?[place.folder] {
            let servers = Self.refined(reading.list.servers, by: live)
            if servers != reading.list.servers {
                reading.list.servers = servers
                store(reading, at: place)
            }
        }
        return live
    }

    /// A running process keeps its servers until nothing runs in it; then the session opens again with the choice.
    public func setToolServer(_ server: ToolServer, on: Bool, in ref: SessionRef) async {
        guard server.canSwitch, let controller = hostedController(for: ref) else { return }
        var choices = controller.request.toolServers ?? .unchosen
        choices.set(server, on: on)
        controller.setToolServers(choices == .unchosen ? nil : choices)
        await suspendOutdatedSessions()
    }

    // MARK: - Mac apps

    /// Whether the sessions of `engine` can be given the apps on this Mac; nil when they have no such choice.
    public func appControlState(of engine: EngineID) async -> AppControlState? {
        await engines[engine]?.appControlState()
    }

    /// Like `setToolServer`: a running process keeps what it has until nothing runs in it.
    public func setMacApps(_ on: Bool, in ref: SessionRef) async {
        guard let controller = hostedController(for: ref) else { return }
        controller.setMacApps(on)
        await suspendOutdatedSessions()
    }

    // MARK: - Signing in

    /// By the agent's own name for the server.
    public func signIns(of engine: EngineID) -> [String: ServerSignIn] { signIns[engine] ?? [:] }

    /// Through the session's process, which then has the tools at once; without a session, from the settings.
    public func signIn(to server: String, of engine: EngineID, from ref: SessionRef?,
                       open: @escaping @MainActor @Sendable (URL) -> Void) {
        guard signIns(of: engine)[server] != .waiting, let agent = engines[engine] else { return }
        let controller = ref.flatMap(hostedController)
        let folder = noFolder.folder
        signIns[engine, default: [:]][server] = .waiting
        signInTasks[ToolServerReadings.Place(engine: engine, folder: server)] = Task { [weak self] in
            let openSafely: OpenSignInPage = { page in
                guard page.scheme?.lowercased() == "https" else {
                    throw SignInFailed("Its sign-in page isn’t secure, so Shuttle didn’t open it.")
                }
                // The agent may answer only after the user gave up.
                try Task.checkCancellation()
                await open(page)
            }
            var result: ServerSignIn?
            do {
                if let controller {
                    try await controller.signIn(to: server, open: openSafely)
                } else {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try await agent.signIn(to: server, in: folder, open: openSafely)
                }
            } catch let error as SignInFailed {
                result = .failed(error.reason.flatMap(ToolServer.safeLine))
            } catch {
                result = .failed(ToolServer.safeLine(error.localizedDescription))
            }
            if !Task.isCancelled { self?.signInEnded(server, of: engine, result, by: controller) }
            await self?.suspendOutdatedSessions()
        }
    }

    public func cancelSignIn(to server: String, of engine: EngineID) {
        guard signIns(of: engine)[server] == .waiting else { return }
        signIns[engine]?[server] = nil
        signInTasks.removeValue(forKey: ToolServerReadings.Place(engine: engine, folder: server))?.cancel()
    }

    private func signInEnded(_ server: String, of engine: EngineID, _ result: ServerSignIn?,
                             by origin: SessionController?) {
        signInTasks[ToolServerReadings.Place(engine: engine, folder: server)] = nil
        signIns[engine]?[server] = result
        guard result == nil else { return }
        for ref in hostedRefs where ref.engine == engine {
            guard let controller = hostedController(for: ref), controller !== origin else { continue }
            Task { await controller.reconnect(server) }
        }
        noteReady(server, of: engine)
        Task {
            // One under way may have been read before the sign-in.
            for (place, reading) in serverReadings.underWay where place.engine == engine { await reading.value }
            noteReady(server, of: engine)
            await refreshToolServers(of: engine, in: nil)
        }
    }

    /// Its tools are only known once the list is read again.
    private func noteReady(_ server: String, of engine: EngineID) {
        for folder in (serverReadings.known[engine.rawValue] ?? [:]).keys {
            guard var reading = serverReadings.known[engine.rawValue]?[folder],
                  let index = reading.list.servers.firstIndex(where: { $0.id == server }) else { continue }
            reading.list.servers[index].state = .ready
            reading.readAt = .distantPast
            serverReadings.known[engine.rawValue]?[folder] = reading
        }
        serverListVersion += 1
    }
}
