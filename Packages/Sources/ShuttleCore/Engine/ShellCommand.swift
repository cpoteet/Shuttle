/// One simple command of a shell line, with how it is joined to its neighbors.
struct ShellCommand: Equatable {
    enum Joint: Equatable { case edge, and, or, pipe, next, background }

    /// Without quotes; what a `$(…)` would put in isn't known, so it stays as `$`.
    var words: [String] = []
    var before = Joint.edge
    var after = Joint.edge
    var writesToFile = false
    /// Inside an `if`, a loop or a `case`, so it may not have run.
    var isConditional = false

    static func split(_ text: String) -> [ShellCommand] {
        var reader = ShellReader(text)
        return reader.commands()
    }
}

private struct ShellReader {
    private static let openers: Set<String> = ["if", "for", "while", "until", "case", "select"]
    private static let closers: Set<String> = ["fi", "done", "esac"]
    /// Words that come before a command and aren't one.
    private static let leaders: Set<String> = [
        "if", "while", "until", "then", "do", "else", "elif", "{", "}", "!", "time", "command", "env", "nohup",
    ]

    private let bytes: [UInt8]
    private var at = 0
    private var heredocs: [(end: [UInt8], stripsTabs: Bool)] = []
    private var depth = 0

    init(_ text: String) { bytes = Array(text.utf8) }

    private func peek(_ offset: Int = 0) -> UInt8? { at + offset < bytes.count ? bytes[at + offset] : nil }

    private mutating func skip(_ character: Character) -> Bool {
        guard peek() == character.asciiValue else { return false }
        at += 1
        return true
    }

    // MARK: - Commands

    mutating func commands() -> [ShellCommand] {
        var found: [ShellCommand] = []
        var current = ShellCommand()
        func close(_ joint: ShellCommand.Joint) {
            var next = ShellCommand()
            if current.words.isEmpty {
                // A line break after `&&` continues the list.
                next.before = joint == .next ? current.before : joint
            } else {
                current.after = joint
                next.before = joint
                found.append(current)
            }
            current = next
        }
        while let byte = peek() {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"):
                at += 1
            case UInt8(ascii: "\\") where peek(1) == UInt8(ascii: "\n"):
                at += 2
            case UInt8(ascii: "\n"):
                at += 1
                close(.next)
                skipHeredocs()
            case UInt8(ascii: ";"), UInt8(ascii: "("), UInt8(ascii: ")"):
                at += 1
                close(.next)
            case UInt8(ascii: "|"):
                at += 1
                if skip("|") {
                    close(.or)
                } else {
                    _ = skip("&")
                    close(.pipe)
                }
            case UInt8(ascii: "&") where peek(1) != UInt8(ascii: ">"):
                at += 1
                close(skip("&") ? .and : .background)
            case UInt8(ascii: "&"), UInt8(ascii: "<"), UInt8(ascii: ">"):
                if redirect() { current.writesToFile = true }
            case UInt8(ascii: "#"):
                while let next = peek(), next != UInt8(ascii: "\n") { at += 1 }
            default:
                let word = word()
                let isDescriptor = !word.isEmpty && word.allSatisfy(\.isNumber)
                    && (peek() == UInt8(ascii: ">") || peek() == UInt8(ascii: "<"))
                if !isDescriptor { add(word, to: &current) }
            }
        }
        close(.edge)
        return found
    }

    private mutating func add(_ word: String, to command: inout ShellCommand) {
        guard command.words.isEmpty else { return command.words.append(word) }
        if Self.closers.contains(word) { depth = max(0, depth - 1) }
        if Self.openers.contains(word) { depth += 1 }
        if depth > 0 { command.isConditional = true }
        if !Self.leaders.contains(word), !Self.isAssignment(word) { command.words.append(word) }
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), let first = word.first, first.isLetter || first == "_" else {
            return false
        }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// True when what the command prints goes to a file.
    private mutating func redirect() -> Bool {
        _ = skip("&")
        if skip("<") {
            guard skip("<") else {
                _ = target()
                return false
            }
            if skip("<") {
                _ = target()
                return false
            }
            let stripsTabs = skip("-")
            heredocs.append((Array(target().utf8), stripsTabs))
            return false
        }
        _ = skip(">")
        _ = skip(">")
        _ = skip("|")
        let isDescriptor = skip("&")
        let name = target()
        return !isDescriptor && !name.isEmpty
    }

    private mutating func target() -> String {
        while skip(" ") || skip("\t") {}
        return word()
    }

    private mutating func skipHeredocs() {
        for heredoc in heredocs {
            while at < bytes.count {
                let end = bytes[at...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
                var line = bytes[at..<end]
                at = min(end + 1, bytes.count)
                if heredoc.stripsTabs { line = line.drop { $0 == UInt8(ascii: "\t") } }
                if line.elementsEqual(heredoc.end) { break }
            }
        }
        heredocs = []
    }

    // MARK: - Words

    private mutating func word() -> String {
        var text: [UInt8] = []
        while let byte = peek() {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"), UInt8(ascii: ";"),
                 UInt8(ascii: "&"), UInt8(ascii: "|"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "("),
                 UInt8(ascii: ")"):
                return String(decoding: text, as: UTF8.self)
            case UInt8(ascii: "'"):
                at += 1
                while let next = peek(), next != UInt8(ascii: "'") {
                    text.append(next)
                    at += 1
                }
                at += 1
            case UInt8(ascii: "\""):
                at += 1
                while let next = peek(), next != UInt8(ascii: "\"") { plain(next, into: &text) }
                at += 1
            default:
                plain(byte, into: &text)
            }
        }
        return String(decoding: text, as: UTF8.self)
    }

    private mutating func plain(_ byte: UInt8, into text: inout [UInt8]) {
        at += 1
        switch byte {
        case UInt8(ascii: "\\"):
            guard let next = peek() else { return }
            at += 1
            if next != UInt8(ascii: "\n") { text.append(next) }
        case UInt8(ascii: "`"):
            text.append(UInt8(ascii: "$"))
            while let next = peek(), next != byte { at += next == UInt8(ascii: "\\") ? 2 : 1 }
            at += 1
        case UInt8(ascii: "$") where peek() == UInt8(ascii: "("):
            at += 1
            text.append(byte)
            skipSubstitution()
        default:
            text.append(byte)
        }
    }

    /// To the `)` that ends a `$(`, past quotes and heredocs of its own.
    private mutating func skipSubstitution() {
        let outer = heredocs
        heredocs = []
        defer { heredocs = outer }
        var open = 1
        while let byte = peek() {
            switch byte {
            case UInt8(ascii: "("):
                at += 1
                open += 1
            case UInt8(ascii: ")"):
                at += 1
                open -= 1
                if open == 0 { return }
            case UInt8(ascii: "\n"):
                at += 1
                skipHeredocs()
            case UInt8(ascii: "<"), UInt8(ascii: ">"):
                _ = redirect()
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: ";"), UInt8(ascii: "&"),
                 UInt8(ascii: "|"):
                at += 1
            default:
                _ = word()
            }
        }
    }
}
