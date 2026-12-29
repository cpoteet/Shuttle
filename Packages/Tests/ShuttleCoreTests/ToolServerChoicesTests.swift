import Foundation
import Testing
@testable import ShuttleCore

extension ToolServer {
    static func fake(_ id: String, source: Source = .user, startsOn: Bool = true, staysOnUnchosen: Bool = false,
                     canSwitch: Bool = true, toolCount: Int? = 2, estimatedTokens: Int? = nil,
                     state: State = .ready, icon: ToolServerIcon? = nil) -> ToolServer {
        ToolServer(id: id, name: id, source: source, toolCount: toolCount,
                   estimatedTokens: estimatedTokens, startsOn: startsOn, staysOnUnchosen: staysOnUnchosen,
                   canSwitch: canSwitch, state: state, icon: icon)
    }
}

@Suite struct ToolServerChoicesTests {
    private let own = ToolServer.fake("own")
    private let account = ToolServer.fake("account", source: .account, startsOn: false)
    private let publishing = ToolServer.fake("publishing", source: .agent, startsOn: false, staysOnUnchosen: true)

    @Test func theRuleHoldsWithoutAChoice() {
        for choices in [nil, ToolServerChoices()] {
            #expect(own.isOn(in: choices))
            #expect(!account.isOn(in: choices))
        }
    }

    @Test func aChoiceWinsOverTheRule() {
        var choices = ToolServerChoices()
        choices.set(own, on: false)
        choices.set(account, on: true)
        #expect(!own.isOn(in: choices))
        #expect(account.isOn(in: choices))
        #expect(choices["own"] == false)
        #expect(choices["account"] == true)
        #expect(choices["other"] == nil)
    }

    @Test func aChoiceBackToTheRuleIsForgotten() {
        var choices = ToolServerChoices()
        choices.set(account, on: true)
        #expect(choices != ToolServerChoices())
        choices.set(account, on: false)
        #expect(choices == ToolServerChoices())
    }

    @Test func nothingStoredKeepsPublishing() {
        #expect(publishing.isOn(in: nil))
        #expect(!publishing.isOn(in: ToolServerChoices()))
    }

    @Test func theFirstChangeKeepsTheRest() {
        var choices = ToolServerChoices.unchosen
        choices.set(account, on: true)
        #expect(publishing.isOn(in: choices))
        #expect(own.isOn(in: choices))
        #expect(account.isOn(in: choices))
        choices.set(publishing, on: false)
        #expect(!publishing.isOn(in: choices))
        choices.set(publishing, on: true)
        choices.set(account, on: false)
        #expect(choices == .unchosen, "back to where it began")
    }

    @Test(arguments: [
        ("401 from https://x.test/?a=b", "401 from …"), ("connect ECONNREFUSED 10.0.0.4:8443", "connect ECONNREFUSED …"),
        ("lookup host.corp.example:443 failed", "lookup … failed"), ("bad token=abc", "bad …"),
        ("key sk-ant-0123456789abcdef0123456789 refused", "key … refused"), ("No such file (os error 2)", "No such file (os error 2)"),
        ("Exited: code 1", "Exited: code 1"),
    ])
    func anErrorTellsNoAddressAndNoKey(raw: String, shown: String) {
        #expect(ToolServer.safeLine(raw) == shown)
    }

    @Test func emptyIsNotNothing() throws {
        func stored(_ choices: ToolServerChoices?) throws -> ToolServerChoices? {
            let data = try JSONEncoder().encode(SessionSettings(model: "m", toolServers: choices))
            return try JSONDecoder().decode(SessionSettings.self, from: data).toolServers
        }
        var some = ToolServerChoices()
        some.set(account, on: true)
        #expect(try stored(nil) == nil)
        #expect(try stored(ToolServerChoices()) == ToolServerChoices())
        #expect(try stored(some) == some)
        #expect(try stored(.unchosen) == .unchosen)
        let older = try JSONDecoder().decode(SessionSettings.self, from: Data(#"{"model":"m"}"#.utf8))
        #expect(older.toolServers == nil)
        let damaged = try JSONDecoder().decode(SessionSettings.self, from: Data(#"{"toolServers":7}"#.utf8))
        #expect(damaged.toolServers == nil)
    }
}
