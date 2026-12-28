import Foundation

// See docs/notes/implementation-notes.md#commands-from-a-reply
/// Which code blocks hold a command the user can run.
nonisolated enum AgentCommand {
    private static let languages: Set = ["bash", "sh", "zsh", "shell"]
    private static let notCommands = ["$ ", "% ", "#"]

    static func text(language: String, code: String) -> String? {
        guard languages.contains(language.lowercased()) else { return nil }
        let command = code.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n"))
        guard !command.isEmpty, command.unicodeScalars.allSatisfy(\.isPlainlyVisible),
              !notCommands.contains(where: command.hasPrefix) else { return nil }
        return command
    }
}

nonisolated extension Unicode.Scalar {
    /// False for a line break too.
    var isPlainlyVisible: Bool {
        if self == " " { return true }
        if properties.isDefaultIgnorableCodePoint { return false }
        return switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .privateUse, .surrogate,
             .unassigned: false
        default: true
        }
    }
}
