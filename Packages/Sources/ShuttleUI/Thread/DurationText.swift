public nonisolated enum DurationText {
    public static func format(milliseconds: Int) -> String {
        guard milliseconds >= 1_000 else { return "<1s" }
        let seconds = milliseconds / 1_000
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3_600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3_600)h \(seconds % 3_600 / 60)m"
    }
}
