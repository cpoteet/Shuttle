// See docs/notes/implementation-notes.md#quitting-the-app
public struct QuitQuestion: Equatable {
    public let title: String
    public let detail: String

    /// nil when a quit stops nothing.
    public init?(running: Int, scheduled: Int) {
        guard running > 0 || scheduled > 0 else { return nil }
        let tasks = scheduled == 1 ? "1 scheduled task" : "\(scheduled) scheduled tasks"
        if running > 0 {
            title = running == 1 ? "1 task still running. Quit and stop it?"
                : "\(running) tasks still running. Quit and stop them?"
            detail = scheduled > 0 ? "\(tasks) won’t run while Shuttle is closed." : ""
        } else {
            title = "\(tasks) won’t run while Shuttle is closed. Quit anyway?"
            detail = ""
        }
    }
}
