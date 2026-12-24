import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexModesTests {
    @Test func optionsFromProfilesAndModes() throws {
        let profiles = try MapperHarness.result("codex-permission-profiles-and-modes", line: 6)
        let modes = try MapperHarness.result("codex-permission-profiles-and-modes", line: 8)
        let options = CodexModes.options(profiles: profiles, collaborationModes: modes)
        #expect(options == [
            PermissionModeOption(id: "read-only", name: "Read only",
                                 summary: "Reads files; asks before edits and internet access"),
            PermissionModeOption(id: "workspace", name: "Workspace",
                                 summary: "Edits files in the workspace; asks before internet access or edits outside it"),
            PermissionModeOption(id: "auto-review", name: "Auto-review",
                                 summary: "Edits in the workspace; an automatic review approves other actions"),
            PermissionModeOption(id: "full-access", name: "Full access",
                                 summary: "Edits anywhere and uses the internet; asks only about risky actions"),
            PermissionModeOption(id: "plan", name: "Plan", summary: "Explores and proposes a plan before editing"),
        ])
    }

    @Test func workspaceSummaryFollowsTheConfiguredNetworkAccess() {
        func summaries(_ defaults: JSONValue?) -> [String] {
            CodexModes.options(profiles: nil, collaborationModes: nil, workspaceDefaults: defaults).map(\.summary)
        }
        let standard = summaries(nil)
        #expect(standard[1] == "Edits files in the workspace; asks before internet access or edits outside it")
        #expect(summaries(["network_access": false]) == standard)
        #expect(summaries(["writable_roots": []]) == standard)
        var expected = standard
        expected[1] = "Edits files in the workspace and uses the internet; asks before edits outside it"
        #expect(summaries(["network_access": true]) == expected)
    }

    @Test func notAskedMeansEveryBuiltIn() {
        #expect(CodexModes.options(profiles: nil, collaborationModes: nil).map(\.id)
            == ["read-only", "workspace", "auto-review", "full-access", "plan"])
    }

    @Test func listsFilterAndAddUserProfiles() {
        let profiles: JSONValue = ["data": [
            ["id": ":read-only", "description": nil, "allowed": true],
            ["id": ":danger-full-access", "description": nil, "allowed": false],
            ["id": "reviewers", "description": "Read everything, write docs/", "allowed": true],
            ["id": "scratch", "description": nil, "allowed": true],
        ]]
        let modes: JSONValue = ["data": [["name": "Default", "mode": "default"]]]
        let options = CodexModes.options(profiles: profiles, collaborationModes: modes)
        #expect(options.map(\.id) == ["read-only", "profile:reviewers", "profile:scratch"])
        #expect(options[1].name == "reviewers" && options[1].summary == "Read everything, write docs/")
        #expect(options[2].name == "scratch")
    }

    @Test func readBackMatchesEachMode() throws {
        let fixture = "codex-permission-profiles-and-modes"
        #expect(CodexModes.id(for: try MapperHarness.result(fixture, line: 23)) == "read-only")
        #expect(CodexModes.id(for: try MapperHarness.result(fixture, line: 26)) == "workspace")
        #expect(CodexModes.id(for: try MapperHarness.result(fixture, line: 29)) == "auto-review")
        #expect(CodexModes.id(for: try MapperHarness.result(fixture, line: 35)) == "full-access")

        guard case .notification(_, let params) = try MapperHarness.incoming("codex-plan-mode-answer-then-plan-item",
                                                                             line: 9) else {
            Issue.record("not a notification")
            return
        }
        let settings = try #require(params["threadSettings"])
        #expect(CodexModes.id(for: settings) == "plan")
        #expect(CodexModes.id(for: settings, ignoringPlan: true) == "read-only")
    }

    @Test func unknownTripleIsCustom() throws {
        let fixture = "codex-permission-profiles-and-modes"
        let id = CodexModes.id(for: try MapperHarness.result(fixture, line: 17))
        #expect(id == "custom:workspaceWrite:never")
        #expect(CodexModes.id(for: try MapperHarness.result(fixture, line: 32)) == "custom:readOnly:never")
        #expect(CodexModes.isCustom(id))
        #expect(CodexModes.option(forCustom: id) == PermissionModeOption(
            id: id, name: "Custom (from config)",
            summary: "Workspace write · never asks: Codex refuses what it finds risky by itself", isReportedOnly: true))
        #expect(CodexModes.option(forCustom: "custom:dangerFullAccess:on-request").summary
            == "Full access · asks when needed")
        #expect(CodexModes.id(for: ["sandbox": ["type": "readOnly"],
                                    "approvalPolicy": ["granular": ["rules": true]]]) == "custom:readOnly:granular")
    }

    @Test func everyModeIDHasAName() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        let engine: any AgentEngine = CodexEngine(codexHome: home)
        for id in ["read-only", "workspace", "auto-review", "full-access", "plan"] {
            #expect(engine.modeOption(for: id) == CodexModes.options(profiles: nil, collaborationModes: nil)
                .first { $0.id == id })
        }
        let custom = "custom:workspaceWrite:never"
        #expect(engine.modeOption(for: custom) == CodexModes.option(forCustom: custom))
        #expect(engine.modeOption(for: "profile:strict") == PermissionModeOption(
            id: "profile:strict", name: "strict", summary: "A permission profile from your config",
            isReportedOnly: true))
        #expect(engine.modeOption(for: "profile:") == nil)
        #expect(engine.modeOption(for: "nonsense") == nil)
    }

    @Test func customModeIsReportedOnly() {
        #expect(CodexModes.option(forCustom: "custom:readOnly:never").isReportedOnly)
        #expect(CodexModes.options(profiles: nil, collaborationModes: nil).allSatisfy { !$0.isReportedOnly })
    }

    @Test func customModeIsSentAtOpen() {
        func fields(_ id: String) -> [String: JSONValue]? { CodexModes.openFields(for: id, profiles: nil) }
        #expect(fields("custom:workspaceWrite:never") == ["sandbox": "workspace-write", "approvalPolicy": "never"])
        #expect(fields("custom:dangerFullAccess:on-request")
            == ["sandbox": "danger-full-access", "approvalPolicy": "on-request"])
        #expect(fields("custom:readOnly:granular") == ["sandbox": "read-only"])
        // Codex no longer takes this policy; the sandbox still counts.
        #expect(fields("custom:readOnly:on-failure") == ["sandbox": "read-only"])
        for id in ["custom:externalSandbox:never", "custom:unknown:unknown", "custom:", "acceptEdits", "",
                   "profile:not-listed"] {
            #expect(fields(id) == nil, "\(id)")
        }
        #expect(fields(CodexModes.plan) == [:])
    }

    @Test(arguments: [
        ("readOnly", "workspaceWrite", "readOnly"), ("readOnly", "dangerFullAccess", "readOnly"),
        ("workspaceWrite", "dangerFullAccess", "workspaceWrite"), ("workspaceWrite", "workspaceWrite", nil),
        ("workspaceWrite", "readOnly", nil), ("dangerFullAccess", "readOnly", nil),
        ("dangerFullAccess", "dangerFullAccess", nil), ("dangerFullAccess", nil, nil),
        ("workspaceWrite", nil, "workspaceWrite"), ("readOnly", "externalSandbox", "readOnly"),
        ("externalSandbox", "dangerFullAccess", nil), (nil, "dangerFullAccess", nil),
    ] as [(String?, String?, String?)])
    func onlyAStricterSandboxIsRestored(last: String?, config: String?, expected: String?) {
        func settings(_ type: String?) -> CodexSettings? {
            type.map { CodexSettings(["sandbox": ["type": .string($0)]]) }
        }
        #expect(CodexModes.sandboxToRestore(last: settings(last), config: settings(config)) == expected)
    }

    @Test func userProfileReadsBack() {
        let settings: JSONValue = ["sandbox": ["type": "workspaceWrite"], "approvalPolicy": "on-request",
                                   "approvalsReviewer": "user",
                                   "activePermissionProfile": ["id": "reviewers", "extends": nil]]
        #expect(CodexModes.id(for: settings) == "profile:reviewers")
        let profiles: JSONValue = ["data": [["id": "reviewers", "description": nil, "allowed": true]]]
        let overrides = CodexModes.overrides(for: "profile:reviewers", current: settings, profiles: profiles)
        #expect(overrides?["permissions"] == "reviewers")
        #expect(overrides?["sandboxPolicy"] == nil)
        #expect(CodexModes.overrides(for: "profile:reviewers", current: settings) == nil)
        #expect(CodexModes.overrides(for: "profile:other", current: settings, profiles: profiles) == nil)
    }

    private static func profiled(reviewer: String, policy: JSONValue = "on-request") -> JSONValue {
        ["sandbox": ["type": "workspaceWrite"], "approvalPolicy": policy, "approvalsReviewer": .string(reviewer),
         "activePermissionProfile": ["id": "dev"]]
    }

    private static let devProfiles: JSONValue = ["data": [["id": "dev", "allowed": true]]]

    @Test func anAutomaticReviewIsPartOfTheMode() {
        #expect(CodexModes.id(for: Self.profiled(reviewer: "auto_review")) == "auto-review:profile:dev")
        #expect(CodexModes.id(for: Self.profiled(reviewer: "user")) == "profile:dev")
        #expect(CodexModes.id(for: Self.profiled(reviewer: "auto_review", policy: "never")) == "profile:dev",
                "nothing is asked, so nothing is reviewed")
        #expect(CodexModes.id(for: ["sandbox": ["type": "workspaceWrite"], "approvalsReviewer": "auto_review",
                                    "approvalPolicy": ["granular": ["rules": true]]])
            == "auto-review:custom:workspaceWrite:granular")
    }

    @Test func anAutomaticReviewIsNamed() {
        #expect(CodexModes.option(for: "auto-review:profile:dev") == PermissionModeOption(
            id: "auto-review:profile:dev", name: "dev · Auto-review",
            summary: "A permission profile from your config · automatic review", isReportedOnly: true))
        #expect(CodexModes.option(for: "auto-review:custom:workspaceWrite:granular") == PermissionModeOption(
            id: "auto-review:custom:workspaceWrite:granular", name: "Custom (from config) · Auto-review",
            summary: "Workspace write · custom approvals · automatic review", isReportedOnly: true))
        for id in ["auto-review:", "auto-review:workspace", "auto-review:profile:",
                   "auto-review:auto-review:profile:dev"] {
            #expect(CodexModes.option(for: id) == nil, "\(id)")
        }
    }

    @Test func aReviewedModeIsSentWithItsReviewer() {
        let profile = CodexModes.openFields(for: "auto-review:profile:dev", profiles: Self.devProfiles)
        #expect(profile == ["permissions": "dev", "approvalsReviewer": "auto_review"])
        #expect(CodexModes.openFields(for: "auto-review:custom:workspaceWrite:granular", profiles: nil)
            == ["sandbox": "workspace-write", "approvalsReviewer": "auto_review"])
        #expect(CodexModes.overrides(for: "auto-review:custom:workspaceWrite:on-request",
                                     current: Self.workspaceCurrent)?["approvalsReviewer"] == "auto_review")
        #expect(CodexModes.overrides(for: "auto-review:workspace", current: Self.workspaceCurrent) == nil)
        #expect(CodexModes.sandboxType(ofMode: "auto-review:custom:readOnly:on-request", beneath: nil) == "readOnly")
    }

    @Test func fullAccessUnderAReviewIsNotShownAsFullAccess() {
        func id(_ reviewer: String) -> String {
            CodexModes.id(for: ["sandbox": ["type": "dangerFullAccess"], "approvalPolicy": CodexModes.fullAccessPolicy,
                                "approvalsReviewer": .string(reviewer)])
        }
        #expect(id("auto_review") == "auto-review:custom:dangerFullAccess:granular")
        #expect(id("user") == CodexModes.fullAccess)
    }

    /// Codex keeps `never` with a profile, and then nothing is asked that could be reviewed.
    @Test func aReviewedProfileAsksAgain() {
        func policy(_ mode: String, under policy: JSONValue?) -> JSONValue? {
            var current: [String: JSONValue] = [:]
            current["approvalPolicy"] = policy
            return CodexModes.overrides(for: mode, current: .object(current),
                                        profiles: Self.devProfiles)?["approvalPolicy"]
        }
        #expect(policy("auto-review:profile:dev", under: "never") == "on-request")
        #expect(policy("auto-review:profile:dev", under: "on-request") == nil)
        #expect(policy("auto-review:profile:dev", under: CodexModes.fullAccessPolicy) == nil)
        #expect(policy("auto-review:profile:dev", under: nil) == nil)
        #expect(policy("profile:dev", under: "never") == nil)
    }

    /// As when a session moves to a folder whose config never asks.
    @Test func aReviewedCustomModeAsksAgain() {
        func policy(under policy: JSONValue) -> JSONValue? {
            CodexModes.overrides(for: "auto-review:custom:workspaceWrite:granular", current: [
                "approvalPolicy": policy, "sandboxPolicy": ["type": "workspaceWrite"],
            ])?["approvalPolicy"]
        }
        #expect(policy(under: "never") == "on-request")
        #expect(policy(under: ["granular": ["rules": true]]) == ["granular": ["rules": true]])
    }

    /// Codex keeps the reviewer of the mode before, also when the config names the user.
    @Test func leavingAnAutomaticReviewForAProfileEndsIt() {
        func reviewer(from current: JSONValue) -> JSONValue? {
            CodexModes.overrides(for: "profile:dev", current: current, profiles: Self.devProfiles)?["approvalsReviewer"]
        }
        #expect(reviewer(from: ["approvalsReviewer": "auto_review"]) == "user")
        #expect(reviewer(from: ["approvalsReviewer": "user"]) == nil)
        #expect(reviewer(from: [:]) == nil, "a new thread takes the config's reviewer, or Codex's default")
        #expect(CodexModes.overrides(for: "custom:workspaceWrite:on-request", current: [
            "approvalsReviewer": "auto_review", "sandboxPolicy": ["type": "workspaceWrite"],
        ])?["approvalsReviewer"] == "user")
    }

    static let workspaceCurrent: JSONValue = [
        "model": "gpt-6-luna", "effort": "low", "approvalPolicy": "never", "approvalsReviewer": "user",
        "sandboxPolicy": ["type": "workspaceWrite", "writableRoots": ["/extra/a", "/extra/b"],
                          "networkAccess": true, "excludeTmpdirEnvVar": false, "excludeSlashTmp": false],
        "collaborationMode": ["mode": "default", "settings": ["model": "gpt-6-luna", "reasoning_effort": "low"]],
    ]

    @Test func modeChangeKeepsNetworkAndExtraRoots() throws {
        let workspace = try #require(CodexModes.overrides(for: "workspace", current: Self.workspaceCurrent))
        #expect(workspace["sandboxPolicy"] == [
            "type": "workspaceWrite", "writableRoots": ["/extra/a", "/extra/b"], "networkAccess": true,
            "excludeTmpdirEnvVar": false, "excludeSlashTmp": false,
        ])
        #expect(workspace["approvalPolicy"] == "on-request")
        #expect(workspace["approvalsReviewer"] == "user")
        #expect(workspace["collaborationMode"] == [
            "mode": "default",
            "settings": ["model": "gpt-6-luna", "reasoning_effort": "low", "developer_instructions": nil],
        ])
        let auto = CodexModes.overrides(for: "auto-review", current: Self.workspaceCurrent)
        #expect(auto?["approvalsReviewer"] == "auto_review")
        #expect(auto?["sandboxPolicy"] == workspace["sandboxPolicy"])
    }

    @Test func readOnlyDropsNetworkAccess() {
        #expect(CodexModes.overrides(for: "read-only", current: Self.workspaceCurrent)?["sandboxPolicy"]
            == ["type": "readOnly"])
        let full = CodexModes.overrides(for: "full-access", current: Self.workspaceCurrent)
        #expect(full?["sandboxPolicy"] == ["type": "dangerFullAccess"])
        #expect(full?["approvalPolicy"] == CodexModes.fullAccessPolicy)
    }

    @Test func fullAccessReadsBackWithEitherPolicy() {
        func id(_ policy: JSONValue) -> String {
            CodexModes.id(for: ["sandbox": ["type": "dangerFullAccess"], "approvalPolicy": policy])
        }
        #expect(id("never") == CodexModes.fullAccess)
        #expect(id(CodexModes.fullAccessPolicy) == CodexModes.fullAccess)
        #expect(id(["granular": ["mcp_elicitations": true, "rules": false, "sandbox_approval": true,
                                 "request_permissions": true, "skill_approval": true]])
            == "custom:dangerFullAccess:granular")
        #expect(CodexModes.openFields(for: CodexModes.fullAccess, profiles: nil)?["approvalPolicy"]
            == CodexModes.fullAccessPolicy)
    }

    static let readOnlyCurrent: JSONValue = [
        "model": "gpt-6-luna", "reasoningEffort": "medium", "cwd": "/p", "approvalPolicy": "on-request",
        "sandbox": ["type": "readOnly", "networkAccess": false],
        "runtimeWorkspaceRoots": ["/p", "/extra/a"],
    ]

    @Test func workspaceFromAnotherTypeTakesTheConfigsValues() throws {
        let config: JSONValue = ["sandbox_workspace_write": [
            "network_access": true, "writable_roots": ["/cache"], "exclude_slash_tmp": true,
        ]]
        let overrides = try #require(CodexModes.overrides(for: "workspace", current: Self.readOnlyCurrent,
                                                          configDefaults: config))
        #expect(overrides["sandboxPolicy"] == ["type": "workspaceWrite", "writableRoots": ["/cache", "/extra/a"],
                                               "networkAccess": true])
        #expect(overrides["collaborationMode"]?["settings"]?["reasoning_effort"] == "medium")

        let table: JSONValue = ["network_access": false]
        #expect(CodexModes.overrides(for: "workspace", current: Self.readOnlyCurrent, configDefaults: table)?[
            "sandboxPolicy"] == ["type": "workspaceWrite", "writableRoots": ["/extra/a"], "networkAccess": false])
    }

    @Test func workspaceWithoutConfigSendsNoNetworkAccess() {
        #expect(CodexModes.overrides(for: "workspace", current: Self.readOnlyCurrent)?["sandboxPolicy"]
            == ["type": "workspaceWrite", "writableRoots": ["/extra/a"]])
        let noExtras: JSONValue = ["model": "m", "sandboxPolicy": ["type": "dangerFullAccess"]]
        #expect(CodexModes.overrides(for: "workspace", current: noExtras)?["sandboxPolicy"]
            == ["type": "workspaceWrite"])
    }

    @Test func readOnlyStaysReadOnlyWithItsNetwork() {
        let current: JSONValue = ["model": "m", "sandboxPolicy": ["type": "readOnly", "networkAccess": true]]
        #expect(CodexModes.overrides(for: "read-only", current: current)?["sandboxPolicy"]
            == ["type": "readOnly", "networkAccess": true])
    }

    @Test func planOverridesOnlyTheCollaborationMode() {
        let current: JSONValue = ["model": "gpt-6-luna", "effort": "low", "approvalPolicy": "on-request",
                                  "sandboxPolicy": ["type": "readOnly", "networkAccess": false]]
        #expect(CodexModes.overrides(for: "plan", current: current) == [
            "collaborationMode": [
                "mode": "plan",
                "settings": ["model": "gpt-6-luna", "reasoning_effort": "low", "developer_instructions": nil],
            ],
        ])
        #expect(CodexModes.overrides(for: "plan", current: ["effort": "low"]) == nil)
    }

    @Test func customOverridesRestoreItsValues() {
        let current: JSONValue = ["model": "m", "approvalPolicy": "on-request", "approvalsReviewer": "user",
                                  "sandboxPolicy": ["type": "workspaceWrite", "networkAccess": true]]
        let overrides = CodexModes.overrides(for: "custom:workspaceWrite:never", current: current)
        #expect(overrides?["sandboxPolicy"]?["type"] == "workspaceWrite")
        #expect(overrides?["sandboxPolicy"]?["networkAccess"] == true)
        #expect(overrides?["approvalPolicy"] == "never")
    }

    @Test(arguments: ["acceptEdits", "", "custom:", "custom:readOnly", "custom:bogus:never", "custom:readOnly:sometimes",
                      "custom:unknown:unknown", "custom:readOnly:on-failure", "profile:", "profile::read-only"])
    func unknownIDHasNoOverrides(_ id: String) {
        let profiles: JSONValue = ["data": [["id": ":read-only", "allowed": true]]]
        #expect(CodexModes.overrides(for: id, current: Self.workspaceCurrent, profiles: profiles) == nil)
    }
}
