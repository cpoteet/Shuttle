import ShuttleCore
import Testing
@testable import ShuttleUI

@Suite struct ToolServerRowsTests {
    private static func server(_ id: String, _ source: ToolServer.Source = .user, tools: Int? = 2, tokens: Int? = nil,
                               startsOn: Bool = true, canSwitch: Bool = true,
                               state: ToolServer.State = .ready) -> ToolServer {
        ToolServer(id: id, name: id, source: source, toolCount: tools, estimatedTokens: tokens, startsOn: startsOn,
                   canSwitch: canSwitch, state: state)
    }

    private static func rows(_ servers: [ToolServer], live: [ToolServer]? = nil,
                             choices: ToolServerChoices? = ToolServerChoices(),
                             waiting: ToolServerRows.Waiting? = nil,
                             signIns: [String: ServerSignIn] = [:]) -> ToolServerRows {
        ToolServerRows(list: ToolServerList(servers: servers), live: live, choices: choices, waiting: waiting,
                       signIns: signIns, agentName: "The Agent")
    }

    private static func statuses(_ rows: ToolServerRows) -> [String?] { rows.rows.map(\.status) }

    @Test func rowsGoByName() {
        let rows = Self.rows([Self.server("beta", .account), Self.server("Alpha"), Self.server("gamma", .plugin)])
        #expect(rows.rows.map(\.id) == ["Alpha", "beta", "gamma"])
    }

    @Test func twoOfANameSayWhatTheyAre() {
        func named(_ id: String, _ source: ToolServer.Source) -> ToolServer {
            ToolServer(id: id, name: "Mobbin", source: source, toolCount: 8, startsOn: true)
        }
        let rows = Self.rows([named("a", .plugin), named("b", .account), Self.server("other")]).rows
        #expect(rows.map(\.kind) == ["Plugin", "Connector", nil])
        #expect(rows.first?.detail == "8 tools")
    }

    @Test func aServerThatIsFineSaysNothing() {
        let servers = [Self.server("a"), Self.server("b", startsOn: false, state: .needsSignIn)]
        #expect(Self.statuses(Self.rows(servers, live: [Self.server("a")])) == [nil, nil])
        #expect(Self.rows(servers).rows.map(\.isOn) == [true, false])
    }

    @Test func eachTroubleHasItsWords() {
        for (state, status, help) in [
            (.connecting, "Connecting…", nil), (.needsSignIn, "Needs sign-in", nil),
            (.failed("No such file"), "Didn’t start", "No such file"), (.failed(nil), "Didn’t start", nil),
            (.offInAgent, "Off in The Agent", nil),
        ] as [(ToolServer.State, String, String?)] {
            let server = Self.server("a", state: state)
            for live in [nil, [server]] {
                let row = Self.rows([server], live: live).rows.first
                #expect(row?.status == status)
                #expect(row?.help == help)
            }
        }
        #expect(Self.rows([Self.server("a", state: .offInAgent)]).rows.first?.isOn == false)
    }

    @Test func aSignInIsOfferedAndFollowed() {
        for (signIn, status, detail) in [(nil, "Needs sign-in", "Needs sign-in"), (.waiting, "Signing in…", "Signing in…"),
                                         (.failed("denied"), "Sign-in failed", "Sign-in failed: denied"),
                                         (.failed(nil), "Sign-in failed", "Sign-in failed")]
            as [(ServerSignIn?, String, String)] {
            let row = Self.rows([Self.server("a", state: .needsSignIn)], signIns: signIn.map { ["a": $0] } ?? [:]).rows.first
            #expect(row?.needsSignIn == true)
            #expect(row?.signIn == signIn)
            #expect(row?.status == status)
            #expect(row?.detail == detail)
        }
        let connected = Self.rows([Self.server("a", state: .needsSignIn)], live: [Self.server("a")]).rows.first
        #expect(connected?.needsSignIn == false)
        let off = Self.rows([Self.server("a", startsOn: false, state: .needsSignIn)]).rows.first
        #expect(off?.needsSignIn == false)
    }

    @Test func theLiveStateWins() {
        let row = Self.rows([Self.server("a", state: .needsSignIn)], live: [Self.server("a", tools: 9)]).rows.first
        #expect(row?.status == nil)
        #expect(row?.server.toolCount == 9)
    }

    @Test func onButMissingIsUnavailableOnceTheOthersAreThere() {
        let servers = [Self.server("a"), Self.server("b")]
        #expect(Self.statuses(Self.rows(servers, live: [Self.server("a")])) == [nil, "Unavailable"])
        #expect(Self.statuses(Self.rows(servers, live: [Self.server("a", state: .connecting)])) == ["Connecting…", nil])
        #expect(Self.statuses(Self.rows(servers)) == [nil, nil])
    }

    @Test func aChangeSaysWhatItWaitsFor() {
        let servers = [Self.server("a"), Self.server("b", startsOn: false), Self.server("c")]
        var choices = ToolServerChoices()
        choices.set(servers[0], on: false)
        choices.set(servers[1], on: true)
        let live = [servers[0], servers[2]]
        #expect(Self.statuses(Self.rows(servers, live: live, choices: choices, waiting: .reply))
            == ["After this reply", "After this reply", nil])
        #expect(Self.statuses(Self.rows(servers, live: live, choices: choices, waiting: .work))
            == ["After running work", "After running work", nil])
        #expect(Self.statuses(Self.rows(servers, live: nil, choices: choices, waiting: .reply)) == [nil, nil, nil])
    }

    @Test func offInTheAgentSinceTheListWasReadCannotBeSwitched() {
        let row = Self.rows([Self.server("a")], live: [Self.server("a", canSwitch: false, state: .offInAgent)]).rows.first
        #expect(row?.isOn == false)
        #expect(row?.server.canSwitch == false)
        #expect(row?.status == "Off in The Agent")
    }

    @Test func aServerOnlyTheProcessKnowsIsListed() {
        #expect(Self.rows([], live: [Self.server("new")]).rows.map(\.id) == ["new"])
    }

    @Test func detail() {
        func detail(_ server: ToolServer) -> String? { Self.rows([server]).rows.first?.detail }
        #expect(detail(Self.server("a", tools: 1, tokens: 36)) == "1 tool, under 100 tokens")
        #expect(detail(Self.server("a", tools: 31, tokens: 748)) == "31 tools, about 750 tokens")
        #expect(detail(Self.server("a", tools: 1200, tokens: 10_977)) == "1,200 tools, about 11,000 tokens")
        #expect(detail(Self.server("a", tools: 3)) == "3 tools")
        #expect(detail(Self.server("a", tools: nil)) == "Not running")
        #expect(detail(Self.server("a", state: .needsSignIn)) == "Needs sign-in")
        #expect(detail(Self.server("a", .plugin, tools: 3, canSwitch: false)) == "3 tools, always on with its plugin")
    }

    @Test func settingsGroups() {
        let servers = [Self.server("mail", .account), Self.server("own"), Self.server("plug", .plugin),
                       Self.server("fixed", .plugin, canSwitch: false), Self.server("pages", .agent),
                       Self.server("project", .project)]
        let groups = Self.rows(servers).groups(agentName: "The Agent")
        #expect(groups.map(\.title) == ["Connectors", "Servers", "From plugins", "From The Agent"])
        #expect(groups.map { $0.rows.map(\.id) } == [["mail"], ["own", "plug"], ["fixed"], ["pages"]])
    }

    @Test func anEmptyListIsNotOneStillBeingRead() {
        #expect(ToolServersPlaceholder.text(isUnread: false, isKnown: true) == "No MCP servers")
        #expect(ToolServersPlaceholder.text(isUnread: false, isKnown: false) == "Reading the list…")
        #expect(ToolServersPlaceholder.text(isUnread: true, isKnown: false) == "The list couldn’t be read.")
    }

    @Test func theTotalCountsWhatIsOn() {
        let servers = [Self.server("a", tokens: 2590), Self.server("b", tokens: 9999, startsOn: false),
                       Self.server("p", .project, tokens: 5000)]
        #expect(Self.rows(servers).total == "About 2,600 tokens at the start of a session")
        #expect(Self.rows([Self.server("a", tokens: 50, startsOn: false)]).total == "No tokens at the start of a session")
        #expect(Self.rows([Self.server("a")]).total == nil)
    }
}
