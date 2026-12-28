import AppKit

// See docs/notes/implementation-notes.md#light-dark-and-system
public nonisolated enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark
    case system

    public static let storageKey = "appearance"
    public static let defaultValue = AppTheme.system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .light: "Light"
        case .dark: "Dark"
        case .system: "System"
        }
    }

    public var appearanceName: NSAppearance.Name? {
        switch self {
        case .light: .aqua
        case .dark: .darkAqua
        case .system: nil
        }
    }

    public static func stored(in defaults: UserDefaults) -> AppTheme {
        defaults.string(forKey: storageKey).flatMap(AppTheme.init) ?? defaultValue
    }

    @MainActor public func apply() { NSApp.appearance = appearanceName.flatMap(NSAppearance.init(named:)) }
}
