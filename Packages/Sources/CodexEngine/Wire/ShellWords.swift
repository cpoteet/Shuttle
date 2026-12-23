/// Splits a line of quoted shell words, without expanding anything.
enum ShellWords {
    /// nil when a quote or a backslash is left open.
    static func split(_ line: String) -> [String]? {
        var words: [String] = []
        var word: String.UnicodeScalarView?
        var scalars = line.unicodeScalars.makeIterator()
        while let next = scalars.next() {
            switch next {
            case " ", "\t", "\n":
                if let ended = word { words.append(String(ended)) }
                word = nil
            case "'":
                var text = word ?? .init()
                while true {
                    guard let quoted = scalars.next() else { return nil }
                    if quoted == "'" { break }
                    text.append(quoted)
                }
                word = text
            case "\"":
                var text = word ?? .init()
                while true {
                    guard let quoted = scalars.next() else { return nil }
                    if quoted == "\"" { break }
                    guard quoted == "\\" else {
                        text.append(quoted)
                        continue
                    }
                    guard let escaped = scalars.next() else { return nil }
                    if escaped == "\n" { continue }
                    if !["$", "`", "\"", "\\"].contains(escaped) { text.append("\\") }
                    text.append(escaped)
                }
                word = text
            case "\\":
                guard let escaped = scalars.next() else { return nil }
                if escaped != "\n" { word = (word ?? .init()) + [escaped] }
            default:
                word = (word ?? .init()) + [next]
            }
        }
        if let word { words.append(String(word)) }
        return words
    }
}
