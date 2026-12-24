// See docs/notes/implementation-notes.md#telling-the-agent-what-a-reply-can-show
public enum AgentInstructions {
    public static let shownFiles = "The user reads your replies in an app that shows pictures, sound and video in the "
        + "reply itself. When the user would want to see or hear such a file, for example a screenshot or a comparison "
        + "you rendered, put ![title](/absolute/path) on a line of its own, outside lists and code blocks. Do that "
        + "instead of opening the file in another app, describing it or imitating it with text. The app reads the file "
        + "from that path each time the conversation is shown, so never delete, move or overwrite a file you showed, "
        + "also when you clean up temporary files later, unless the user asks for it."

    public static func joined(_ parts: [String?]) -> String {
        parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
