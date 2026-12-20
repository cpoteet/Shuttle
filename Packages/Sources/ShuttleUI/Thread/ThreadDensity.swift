// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/Models/ThreadDensity.swift, Apache License 2.0. Changed: storage key, title, no focus-mode migration.

/// Changes rows only, never what the agent sees.
public nonisolated enum ThreadDensity: String, CaseIterable, Identifiable, Sendable {
    case full
    case summary
    case answersOnly

    public static let storageKey = "showToolActivity"
    public static let defaultValue = ThreadDensity.summary

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .full: "Full"
        case .summary: "Summary"
        case .answersOnly: "Answers only"
        }
    }
}
