import Foundation
import ShuttleCore

struct CodexSettings: Equatable {
    var model: String?
    var effort: String?
    /// nil when the snapshot does not name a tier.
    var serviceTier: JSONValue?
    var approvalPolicy: JSONValue?
    var approvalsReviewer: String?
    var sandboxPolicy: JSONValue?
    var cwd: String?
    var runtimeWorkspaceRoots: [String]?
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
        let roots = value["runtimeWorkspaceRoots"]?.arrayValue
            ?? value["environments"]?[0]?["runtimeWorkspaceRoots"]?.arrayValue
        runtimeWorkspaceRoots = roots?.compactMap(\.stringValue)
        collaborationMode = value["collaborationMode"]?["mode"]?.stringValue
        activeProfile = value["activePermissionProfile"]?["id"]?.stringValue
    }

    var sandboxType: String? { sandboxPolicy?["type"]?.stringValue }

    var policyName: String? {
        switch approvalPolicy {
        case .string(let name): name
        case .object: "granular"
        default: nil
        }
    }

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

    private static let customPrefix = "custom:"
    private static let profilePrefix = "profile:"

    private static let builtIns: [PermissionModeOption] = [
        PermissionModeOption(id: readOnly, name: "Read only",
                             summary: "Reads files; asks before edits and internet access"),
        PermissionModeOption(id: workspace, name: "Workspace",
                             summary: "Edits files in the workspace; asks before internet access or edits outside it"),
        PermissionModeOption(id: autoReview, name: "Auto-review",
                             summary: "Edits in the workspace; an automatic review approves other actions"),
        PermissionModeOption(id: fullAccess, name: "Full access",
                             summary: "Edits anywhere and uses the internet without asking"),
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
        if let profile = settings.activeProfile, !profile.hasPrefix(":") { return profilePrefix + profile }
        let sandbox = settings.sandboxType ?? "unknown"
        let policy = settings.policyName ?? "unknown"
        let reviewer = settings.approvalsReviewer ?? "user"
        switch (sandbox, policy, reviewer) {
        case ("readOnly", "on-request", "user"): return readOnly
        case ("workspaceWrite", "on-request", "user"): return workspace
        case ("workspaceWrite", "on-request", "auto_review"): return autoReview
        case ("dangerFullAccess", "never", _): return fullAccess
        default: return "\(customPrefix)\(sandbox):\(policy)"
        }
    }

    static func isCustom(_ id: String) -> Bool { id.hasPrefix(customPrefix) }

    static func option(forCustom id: String) -> PermissionModeOption {
        let (sandbox, policy) = customParts(id)
        return PermissionModeOption(id: id, name: "Custom (from config)",
                                    summary: "\(sandboxLabel(sandbox)) · \(policyLabel(policy))")
    }

    /// nil for an id that is no mode; see docs/notes/implementation-notes.md#codex-modes
    static func overrides(for id: String, current settings: JSONValue, profiles: JSONValue? = nil,
                          configDefaults: JSONValue? = nil) -> JSONValue? {
        let current = CodexSettings(settings)
        if id == plan { return collaboration(plan, current).map { ["collaborationMode": $0] } }

        var fields: [String: JSONValue] = [:]
        fields["collaborationMode"] = collaboration("default", current)
        if id.hasPrefix(profilePrefix) {
            let profile = String(id.dropFirst(profilePrefix.count))
            let listed = profiles.map(profileEntries) ?? []
            guard listed.contains(where: { $0.id == profile && $0.allowed && !profile.hasPrefix(":") }) else {
                return nil
            }
            fields["permissions"] = .string(profile)
            return .object(fields)
        }

        let sandbox: String
        let policy: JSONValue?
        var reviewer = "user"
        switch id {
        case readOnly: (sandbox, policy) = ("readOnly", "on-request")
        case workspace: (sandbox, policy) = ("workspaceWrite", "on-request")
        case autoReview: (sandbox, policy, reviewer) = ("workspaceWrite", "on-request", "auto_review")
        case fullAccess: (sandbox, policy) = ("dangerFullAccess", "never")
        default:
            guard isCustom(id) else { return nil }
            let parts = customParts(id)
            guard sandboxTypes.contains(parts.sandbox), policyNames.contains(parts.policy) else { return nil }
            sandbox = parts.sandbox
            policy = parts.policy == "granular" ? current.approvalPolicy : .string(parts.policy)
            reviewer = current.approvalsReviewer ?? "user"
            guard policy != nil else { return nil }
        }
        fields["sandboxPolicy"] = sandboxPolicy(sandbox, from: current, configDefaults: configDefaults)
        fields["approvalPolicy"] = policy
        fields["approvalsReviewer"] = .string(reviewer)
        return .object(fields)
    }

    /// What `thread/start` and `thread/resume` can carry of a mode; empty for Plan, a custom or an unknown mode.
    static func openFields(for id: String, profiles: JSONValue?) -> [String: JSONValue] {
        guard !isCustom(id), var fields = overrides(for: id, current: [:], profiles: profiles)?.objectValue else {
            return [:]
        }
        let policy = fields.removeValue(forKey: "sandboxPolicy")
        fields["sandbox"] = policy?["type"]?.stringValue.flatMap { sandboxNames[$0] }.map(JSONValue.string)
        return fields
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
    private static let policyNames: Set = ["untrusted", "on-request", "on-failure", "never", "granular"]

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
        case "never": "never asks"
        case "on-request": "asks when needed"
        case "untrusted": "asks before untrusted commands"
        case "on-failure": "asks when a command fails"
        case "granular": "custom approvals"
        default: policy
        }
    }
}
