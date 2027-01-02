import ClaudeEngine
import CodexEngine
import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#seeing-the-setup-states
/// Everything the agents use, in a folder that `scripts/setup-state.sh` makes, so no real sign-in is touched.
struct SetupFolder {
    private static let variable = "SHUTTLE_SETUP_FOLDER"
    private static let parts = ["brew", "claude", "codex", "home", "storage"]

    let root: URL

    /// nil in normal use. A folder that isn't complete ends the app: the real sign-ins must never stand in for it.
    static let current: SetupFolder? = {
        guard AppIdentity.current.name == "Shuttle Dev",
              let path = ProcessInfo.processInfo.environment[variable] else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        for part in parts {
            var isFolder: ObjCBool = false
            guard path.hasPrefix("/"),
                  FileManager.default.fileExists(atPath: root.appending(path: part).path, isDirectory: &isFolder),
                  isFolder.boolValue else { fatalError("\(variable) has no folder \(part): \(path)") }
        }
        return SetupFolder(root: root)
    }()

    private func part(_ name: String) -> URL { root.appending(path: name, directoryHint: .isDirectory) }

    var storage: URL { part("storage") }

    private var locator: CLILocator { CLILocator(homebrewPrefixes: [part("brew").path]) }

    func claude(drift: DriftRecorder, appControl: any AppControl) -> ClaudeEngine {
        let config = part("claude")
        return ClaudeEngine(locator: locator, stateFile: config.appending(path: ".claude.json"),
                            extraEnvironment: ["CLAUDE_CONFIG_DIR": config.path],
                            projectsRoot: config.appending(path: "projects", directoryHint: .isDirectory),
                            tasksRoot: config.appending(path: "tasks", directoryHint: .isDirectory),
                            desktopSessionsRoot: part("home").appending(path: "desktop", directoryHint: .isDirectory),
                            cache: storage, drift: drift,
                            sessionsRoot: config.appending(path: "sessions", directoryHint: .isDirectory),
                            settingsFile: config.appending(path: "settings.json"), home: part("home"),
                            appControl: appControl)
    }

    func codex(drift: DriftRecorder) -> CodexEngine {
        CodexEngine(locator: locator, codexHome: part("codex"), drift: drift)
    }
}
