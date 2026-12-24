import Foundation
import ShuttleCore

struct CodexSettings: Equatable, Sendable {
    var model: String?
    var effort: String?
    /// nil when the snapshot does not name a tier.
    var serviceTier: JSONValue?
    var approvalPolicy: JSONValue?
    var approvalsReviewer: String?
    var sandboxPolicy: JSONValue?
    var cwd: String?
    var runtimeWorkspaceRoots: [String]?
    var environments: [JSONValue]?
    var collaborationMode: String?
    var activeProfile: String?

    init(_ value: JSONValue) {
        model = value["model"]?.stringValue
        effort = value["effort"]?.stringValue ?? value["reasoningEffort"]?.stringValue
        serviceTier = value.objectValue?.keys.contains("serviceTier") == true ? value["serviceTier"] : nil
        approvalPolicy = value["approvalPolicy"].flatMap { $0.isNull ? nil : $0 }
        approvalsReviewer = value["approvalsReviewer"]?.stringValue
        sandboxPolicy = [value["sandboxPolicy"], value["sandbox"]].compactMap { $0 }.first { $0.objectValue != nil }
        cwd = value["cwd"]?.stringValue
        environments = value["environments"]?.arrayValue ?? value["thread"]?["environments"]?.arrayValue
        let roots = value["runtimeWorkspaceRoots"]?.arrayValue
            ?? value["environments"]?[0]?["runtimeWorkspaceRoots"]?.arrayValue
        runtimeWorkspaceRoots = roots?.compactMap(\.stringValue)
        collaborationMode = value["collaborationMode"]?["mode"]?.stringValue
        activeProfile = value["activePermissionProfile"]?["id"]?.stringValue
    }

    /// Only the three keys that decide a mode; the config holds the user's own data.
    init(config: JSONValue) {
        var fields: [String: JSONValue] = [:]
        fields["sandboxPolicy"] = config["sandbox_mode"]?.stringValue.flatMap(CodexModes.sandboxType(named:))
            .map { ["type": .string($0)] }
        fields["approvalPolicy"] = config["approval_policy"]
        fields["approvalsReviewer"] = config["approvals_reviewer"]
        self.init(.object(fields))
    }

    /// Off when no tier is named: the server then uses its standard one.
    var isFast: Bool { ["priority", "fast"].contains(serviceTier?.stringValue) }

    var sandboxType: String? { sandboxPolicy?["type"]?.stringValue }

    var policyName: String? {
        switch approvalPolicy {
        case .string(let name): name
        case .object: "granular"
        default: nil
        }
    }

    /// `never` asks nothing, so there is nothing to review.
    var isAutoReviewed: Bool { approvalsReviewer == "auto_review" && canBeReviewed }

    /// False without a policy, which is then not known.
    var leavesNothingToReview: Bool { policyName != nil && !canBeReviewed }

    private var canBeReviewed: Bool { ["on-request", "granular"].contains(policyName) }

    var extraRoots: [String] {
        (runtimeWorkspaceRoots ?? []).filter { $0 != cwd }
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [:]
        fields["model"] = model.map(JSONValue.string)
        fields["effort"] = effort.map(JSONValue.string)
        fields["serviceTier"] = serviceTier
        fields["approvalPolicy"] = approvalPolicy
        fields["approvalsReviewer"] = approvalsReviewer.map(JSONValue.string)
        fields["sandboxPolicy"] = sandboxPolicy
        fields["cwd"] = cwd.map(JSONValue.string)
        fields["runtimeWorkspaceRoots"] = runtimeWorkspaceRoots.map { .array($0.map(JSONValue.string)) }
        fields["environments"] = environments.map(JSONValue.array)
        fields["collaborationMode"] = collaborationMode.map { ["mode": .string($0)] }
        fields["activePermissionProfile"] = activeProfile.map { ["id": .string($0)] }
        return .object(fields)
    }
}

// See docs/notes/implementation-notes.md#codex-modes
enum CodexModes {
    static let readOnly = "read-only"
    static let workspace = "workspace"
    static let autoReview = "auto-review"
    static let fullAccess = "full-access"
    static let plan = "plan"

    // See docs/notes/implementation-notes.md#codex-app-access
    static let fullAccessPolicy: JSONValue = ["granular": [
        "mcp_elicitations": true, "rules": true, "sandbox_approval": true, "request_permissions": true,
        "skill_approval": true,
    ]]

    private static let customPrefix = "custom:"
    private static let profilePrefix = "profile:"
    private static let reviewedPrefix = "auto-review:"

    private static let builtIns: [PermissionModeOption] = [
        PermissionModeOption(id: readOnly, name: "Read only",
                             summary: "Reads files; asks before edits and internet access"),
        PermissionModeOption(id: workspace, name: "Workspace",
                             summary: "Edits files in the workspace; asks before internet access or edits outside it"),
        PermissionModeOption(id: autoReview, name: "Auto-review",
                             summary: "Edits in the workspace; an automatic review approves other actions"),
        PermissionModeOption(id: fullAccess, name: "Full access",
                             summary: "Edits anywhere and uses the internet; asks only about risky actions"),
        PermissionModeOption(id: plan, name: "Plan", summary: "Explores and proposes a plan before editing"),
    ]

    private static let workspaceWithNetwork = PermissionModeOption(
        id: workspace, name: "Workspace",
        summary: "Edits files in the workspace and uses the internet; asks before edits outside it")

    private static let profileOfMode = [
        readOnly: ":read-only", workspace: ":workspace", autoReview: ":workspace", fullAccess: ":danger-full-access",
    ]

    /// A nil list was not asked for, so every built-in it would decide is offered.
    static func options(profiles: JSONValue?, collaborationModes: JSONValue?,
                        workspaceDefaults: JSONValue? = nil) -> [PermissionModeOption] {
        let listed = profiles.map(profileEntries)
        let allowed = listed.map { Set($0.filter(\.allowed).map(\.id)) }
        let hasPlan = collaborationModes.map {
            listEntries($0).contains { $0["mode"]?.stringValue == plan }
        } ?? true

        let usesNetwork = workspaceDefaults?["network_access"]?.boolValue == true
        var options = builtIns.map { $0.id == workspace && usesNetwork ? workspaceWithNetwork : $0 }.filter { option in
            if option.id == plan { return hasPlan }
            guard let allowed, let profile = profileOfMode[option.id] else { return true }
            return allowed.contains(profile)
        }
        for entry in listed ?? [] where entry.allowed && !entry.id.hasPrefix(":") {
            options.append(PermissionModeOption(id: profilePrefix + entry.id, name: entry.id,
                                                summary: entry.description ?? entry.id))
        }
        return options
    }

    static func id(for settings: JSONValue, ignoringPlan: Bool = false) -> String {
        id(for: CodexSettings(settings), ignoringPlan: ignoringPlan)
    }

    static func id(for settings: CodexSettings, ignoringPlan: Bool = false) -> String {
        if !ignoringPlan, settings.collaborationMode == plan { return plan }
        let reviewed = settings.isAutoReviewed ? reviewedPrefix : ""
        if let profile = settings.activeProfile, !profile.hasPrefix(":") { return reviewed + profilePrefix + profile }
        let sandbox = settings.sandboxType ?? "unknown"
        let policy = settings.policyName ?? "unknown"
        let reviewer = settings.approvalsReviewer ?? "user"
        switch (sandbox, policy, reviewer) {
        case ("readOnly", "on-request", "user"): return readOnly
        case ("workspaceWrite", "on-request", "user"): return workspace
        case ("workspaceWrite", "on-request", "auto_review"): return autoReview
        case ("dangerFullAccess", "never", _): return fullAccess
        case (_, "granular", "user") where hasFullAccessPolicy(settings): return fullAccess
        default: return "\(reviewed)\(customPrefix)\(sandbox):\(policy)"
        }
    }

    /// The server may add approval kinds of its own.
    static func hasFullAccessPolicy(_ settings: CodexSettings) -> Bool {
        guard settings.sandboxType == "dangerFullAccess", let kinds = settings.approvalPolicy?["granular"],
              let sent = fullAccessPolicy["granular"]?.objectValue else { return false }
        return sent.keys.allSatisfy { kinds[$0] == true }
    }

    static func isCustom(_ id: String) -> Bool { id.hasPrefix(customPrefix) }

    /// A profile or custom mode whose approvals an automatic review answers; any other id comes back as it is.
    private static func unreviewed(_ id: String) -> (id: String, isReviewed: Bool) {
        let base = String(id.dropFirst(reviewedPrefix.count))
        guard id.hasPrefix(reviewedPrefix), isCustom(base) || base.hasPrefix(profilePrefix) else { return (id, false) }
        return (base, true)
    }

    /// Read back from the server and in no list of its own.
    static func isReportedOnly(_ id: String) -> Bool { isCustom(id) || unreviewed(id).isReviewed }

    /// True when `id` is what the thread has; a mode that names no reviewer leaves that to Codex.
    static func isInForce(_ id: String, reported: String) -> Bool {
        id == reported || unreviewed(reported) == (id, true)
    }

    static func option(forCustom id: String) -> PermissionModeOption {
        let (sandbox, policy) = customParts(id)
        return PermissionModeOption(id: id, name: "Custom (from config)",
                                    summary: "\(sandboxLabel(sandbox)) · \(policyLabel(policy))", isReportedOnly: true)
    }

    /// The option for any id a read-back can give, listed or not.
    static func option(for id: String) -> PermissionModeOption? {
        if case (let base, true) = unreviewed(id) {
            return option(for: base).map {
                PermissionModeOption(id: id, name: "\($0.name) · Auto-review",
                                     summary: "\($0.summary) · automatic review", isReportedOnly: true)
            }
        }
        if isCustom(id) { return option(forCustom: id) }
        guard id.hasPrefix(profilePrefix) else { return builtIns.first { $0.id == id } }
        let profile = String(id.dropFirst(profilePrefix.count))
        guard !profile.isEmpty else { return nil }
        return PermissionModeOption(id: id, name: profile, summary: "A permission profile from your config",
                                    isReportedOnly: true)
    }

    /// nil for an id that is no mode; see docs/notes/implementation-notes.md#codex-modes
    static func overrides(for id: String, current settings: JSONValue, profiles: JSONValue? = nil,
                          configDefaults: JSONValue? = nil) -> JSONValue? {
        let current = CodexSettings(settings)
        if id == plan { return collaboration(plan, current).map { ["collaborationMode": $0] } }
        let (id, isReviewed) = unreviewed(id)

        var fields: [String: JSONValue] = [:]
        fields["collaborationMode"] = collaboration("default", current)
        if id.hasPrefix(profilePrefix) {
            let profile = String(id.dropFirst(profilePrefix.count))
            let listed = profiles.map(profileEntries) ?? []
            guard listed.contains(where: { $0.id == profile && $0.allowed && !profile.hasPrefix(":") }) else {
                return nil
            }
            fields["permissions"] = .string(profile)
            if isReviewed {
                fields["approvalsReviewer"] = "auto_review"
                if current.leavesNothingToReview { fields["approvalPolicy"] = "on-request" }
            } else if current.approvalsReviewer == "auto_review" {
                fields["approvalsReviewer"] = "user"
            }
            return .object(fields)
        }

        let sandbox: String
        let policy: JSONValue?
        var reviewer = isReviewed ? "auto_review" : "user"
        switch id {
        case readOnly: (sandbox, policy) = ("readOnly", "on-request")
        case workspace: (sandbox, policy) = ("workspaceWrite", "on-request")
        case autoReview: (sandbox, policy, reviewer) = ("workspaceWrite", "on-request", "auto_review")
        case fullAccess: (sandbox, policy) = ("dangerFullAccess", fullAccessPolicy)
        default:
            guard isCustom(id) else { return nil }
            let parts = customParts(id)
            guard sandboxTypes.contains(parts.sandbox), policyNames.contains(parts.policy) else { return nil }
            sandbox = parts.sandbox
            let kept = isReviewed && current.leavesNothingToReview ? "on-request" : current.approvalPolicy
            policy = parts.policy == "granular" ? kept : .string(parts.policy)
            guard policy != nil else { return nil }
        }
        fields["sandboxPolicy"] = sandboxPolicy(sandbox, from: current, configDefaults: configDefaults)
        fields["approvalPolicy"] = policy
        fields["approvalsReviewer"] = .string(reviewer)
        return .object(fields)
    }

    /// What `thread/start` and `thread/resume` can carry of a mode, nothing for Plan; nil for an id that is no mode.
    static func openFields(for id: String, profiles: JSONValue?) -> [String: JSONValue]? {
        if id == plan { return [:] }
        if case (let base, let isReviewed) = unreviewed(id), isCustom(base) {
            let (sandbox, policy) = customParts(base)
            guard let name = sandboxNames[sandbox] else { return nil }
            var fields: [String: JSONValue] = ["sandbox": .string(name)]
            if policy != "granular", policyNames.contains(policy) { fields["approvalPolicy"] = .string(policy) }
            if isReviewed { fields["approvalsReviewer"] = "auto_review" }
            return fields
        }
        guard var fields = overrides(for: id, current: [:], profiles: profiles)?.objectValue else { return nil }
        let policy = fields.removeValue(forKey: "sandboxPolicy")
        fields["sandbox"] = policy?["type"]?.stringValue.flatMap { sandboxNames[$0] }.map(JSONValue.string)
        return fields
    }

    // MARK: - Sandboxes

    /// True when the sandbox to open in depends on what the thread last used; Plan is only a collaboration mode.
    static func needsLastSettings(_ request: SessionRequest) -> Bool {
        guard let mode = request.permissionMode else { return true }
        guard mode == plan else { return false }
        return request.previousPermissionMode.map { $0 == plan || openFields(for: $0, profiles: nil) == nil } ?? true
    }

    // See docs/notes/implementation-notes.md#codex-resume-mode
    static func sandboxToRestore(last: CodexSettings?, config: CodexSettings?, shown: String? = nil) -> String? {
        if let last, last.activeProfile != nil {
            return shown.flatMap { isLooser(last.sandboxType, than: $0) ? $0 : nil }
        }
        let known = [last?.sandboxType, shown].compactMap { $0 }.filter { sandboxNames[$0] != nil }
        guard let strictest = known.min(by: { isLooser($1, than: $0) }),
              isLooser(config?.sandboxType, than: strictest) else { return nil }
        return strictest
    }

    /// nil for a mode that does not tell, such as a profile. `beneath`: the mode Plan was added to.
    static func sandboxType(ofMode id: String, beneath: String?) -> String? {
        switch id {
        case readOnly: return "readOnly"
        case workspace, autoReview: return "workspaceWrite"
        case fullAccess: return "dangerFullAccess"
        case plan: return beneath.flatMap { $0 == plan ? nil : sandboxType(ofMode: $0, beneath: nil) }
        default:
            let base = unreviewed(id).id
            let type = customParts(base).sandbox
            return isCustom(base) && sandboxNames[type] != nil ? type : nil
        }
    }

    /// A sandbox Shuttle can't place counts as full access.
    static func isLooser(_ type: String?, than other: String) -> Bool {
        func rank(_ type: String?) -> Int { type == "readOnly" ? 0 : type == "workspaceWrite" ? 1 : 2 }
        return rank(type) > rank(other)
    }

    /// The wire's type for a name as the config, the open params and a thread's file spell it.
    static func sandboxType(named name: String) -> String? {
        sandboxNames.first { $0.value == name }?.key
    }

    static func sandboxName(ofType type: String) -> String? { sandboxNames[type] }

    /// `policy` with the folders in `old` taken out of its writable roots and those in `new` put in.
    static func replacingFolders(_ old: [String], with new: [String], in policy: JSONValue?) -> JSONValue? {
        guard case .object(var fields) = policy, fields["type"] == "workspaceWrite" else { return policy }
        let removed = Set(old.map(resolved)).subtracting(new.map(resolved))
        var roots = (fields["writableRoots"]?.arrayValue ?? []).filter {
            !removed.contains(resolved($0.stringValue ?? ""))
        }
        for folder in new where !roots.contains(.string(folder)) { roots.append(.string(folder)) }
        fields["writableRoots"] = .array(roots)
        return .object(fields)
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    // MARK: - Helpers

    private static let sandboxNames = [
        "readOnly": "read-only", "workspaceWrite": "workspace-write", "dangerFullAccess": "danger-full-access",
    ]

    private struct ProfileEntry {
        let id: String
        let description: String?
        let allowed: Bool
    }

    private static func profileEntries(_ value: JSONValue) -> [ProfileEntry] {
        listEntries(value).compactMap { entry in
            guard let id = entry["id"]?.stringValue else { return nil }
            return ProfileEntry(id: id, description: entry["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                                allowed: entry["allowed"]?.boolValue ?? true)
        }
    }

    static func listEntries(_ value: JSONValue) -> [JSONValue] {
        value["data"]?.arrayValue ?? value.arrayValue ?? []
    }

    private static let sandboxTypes: Set = ["readOnly", "workspaceWrite", "dangerFullAccess", "externalSandbox"]
    private static let policyNames: Set = ["untrusted", "on-request", "never", "granular"]

    // See docs/notes/implementation-notes.md#codex-modes
    private static func sandboxPolicy(_ type: String, from current: CodexSettings,
                                      configDefaults: JSONValue?) -> JSONValue {
        var policy = current.sandboxType == type ? current.sandboxPolicy?.objectValue ?? [:] : [:]
        policy["type"] = .string(type)
        guard type == "workspaceWrite", current.sandboxType != type else { return .object(policy) }
        let table = configDefaults?["sandbox_workspace_write"] ?? configDefaults
        if let network = table?["network_access"]?.boolValue { policy["networkAccess"] = .bool(network) }
        let configured = table?["writable_roots"]?.arrayValue?.compactMap(\.stringValue)
        var roots = configured ?? []
        for root in current.extraRoots where !roots.contains(root) { roots.append(root) }
        if configured != nil || !roots.isEmpty { policy["writableRoots"] = .array(roots.map(JSONValue.string)) }
        return .object(policy)
    }

    private static func collaboration(_ mode: String, _ current: CodexSettings) -> JSONValue? {
        guard let model = current.model else { return nil }
        return ["mode": .string(mode), "settings": [
            "model": .string(model), "reasoning_effort": current.effort.map(JSONValue.string) ?? .null,
            "developer_instructions": .null,
        ]]
    }

    private static func customParts(_ id: String) -> (sandbox: String, policy: String) {
        let parts = id.dropFirst(customPrefix.count).split(separator: ":", maxSplits: 1).map(String.init)
        return (parts.first ?? "unknown", parts.count > 1 ? parts[1] : "unknown")
    }

    private static func sandboxLabel(_ type: String) -> String {
        switch type {
        case "readOnly": "Read only"
        case "workspaceWrite": "Workspace write"
        case "dangerFullAccess": "Full access"
        case "externalSandbox": "External sandbox"
        default: type
        }
    }

    private static func policyLabel(_ policy: String) -> String {
        switch policy {
        case "never": "never asks: Codex refuses what it finds risky by itself"
        case "on-request": "asks when needed"
        case "untrusted": "asks before untrusted commands"
        case "granular": "custom approvals"
        default: policy
        }
    }
}
