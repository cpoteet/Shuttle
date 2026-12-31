import ShuttleCore

enum ClaudeInstructions {
    // See docs/notes/implementation-notes.md#sessions-in-the-cloud
    static let cloudSessions = "Claude Code sessions can also run in the cloud, and those leave no history on this Mac. "
        + "When the user asks about one, or about earlier work that may have been done in one, and you have the tool "
        + "\(cloudReader), read the session with it, paging back as far as you need. It takes the session's ID, which "
        + "is the end of its link: https://claude.ai/code/session_... Look for that link in commit messages, also on "
        + "branches that are not merged and, after git fetch, on remote ones. RemoteTrigger lists the runs of scheduled "
        + "tasks. If you don't find the ID, ask the user for the link. Only read: don't start, message or resume a "
        + "cloud session unless the user asks for that."

    static let cloudReader = "mcp__claude-code-remote__list_events"

    static let everySession = AgentInstructions.joined([AgentInstructions.everySession, cloudSessions])
}
