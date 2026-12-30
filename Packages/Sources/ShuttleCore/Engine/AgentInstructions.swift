// See docs/notes/implementation-notes.md#telling-the-agent-what-a-reply-can-show
public enum AgentInstructions {
    public static let shownFiles = "The user reads your replies in an app that shows pictures, sound and video in the "
        + "reply itself. When the user would want to see or hear such a file, for example a screenshot or a comparison "
        + "you rendered, put ![title](/absolute/path) on a line of its own, outside lists and code blocks. Do that "
        + "instead of opening the file in another app, describing it or imitating it with text. The app reads the file "
        + "from that path each time the conversation is shown, so never delete, move or overwrite a file you showed, "
        + "also when you clean up temporary files later, unless the user asks for it."

    // See docs/notes/implementation-notes.md#commands-from-a-reply
    public static let shellCommands = "When you give the user a shell command to run themselves, put it in a code block "
        + "of its own labeled bash, on one line, without a prompt sign, comments or output. The app shows a button that "
        + "runs it in a new shell that starts in the session's folder, so nothing carries over from one block to the "
        + "next. A block with only cd, export or an activate script therefore does nothing: join it with && to every "
        + "command that needs it. Independent commands each get their own block. Label a block that is not such a "
        + "command, for example output, with its own language or text, never bash."

    // See docs/notes/implementation-notes.md#searching-the-whole-disk
    public static let fileSearches = "Never search the whole disk or the whole home folder, for example with find / or "
        + "find ~, also not as a fallback in a longer command. macOS then asks the user to let this app into their "
        + "Desktop, Downloads, music and cloud drives. Search the session's folder, and look for anything else only in "
        + "the specific folders where it is likely to be. If it isn't there, ask the user where it is. Search more "
        + "widely only when the user asks for it."

    public static let everySession = joined([shownFiles, shellCommands, fileSearches])

    public static func joined(_ parts: [String?]) -> String {
        parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
