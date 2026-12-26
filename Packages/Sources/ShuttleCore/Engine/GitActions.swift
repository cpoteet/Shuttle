import Foundation

/// What a git command did to the repository's history.
public enum GitAction: Sendable, Equatable {
    case committed
    case merged(String?)
    case pushed(to: String?)
}

// See docs/notes/implementation-notes.md#git-in-the-work-line
public enum GitActions {
    public static func find(in command: String, output: String?, succeeded: Bool) -> [GitAction] {
        guard command.contains("git") else { return [] }
        let commands = ShellCommand.split(command)
        let steps = commands.indices.compactMap { GitStep(commands[$0], at: $0) }
        guard !steps.isEmpty else { return [] }
        let report = GitReport(output ?? "", statuses: commands.count(where: GitStep.printsStatus))

        var said = report.actions
        var found: [GitAction] = []
        for (position, step) in steps.enumerated() {
            let later = steps[(position + 1)...]
            if !step.isQuiet, let action = said[step.kind]?.first {
                said[step.kind]?.removeFirst()
                found += step.kind == .merge ? step.actions : [action]
            } else if step.isQuiet || commands[step.index].after == .pipe,
                      isTrusted(step, in: commands, report: report, succeeded: succeeded,
                                pushFollows: later.contains { $0.kind == .push }) {
                found += step.actions
            }
            // One command can report more than once: a loop, or several branches.
            if !step.isQuiet, !later.contains(where: { $0.kind == step.kind && !$0.isQuiet }) {
                found += said.removeValue(forKey: step.kind) ?? []
            }
        }
        return found
    }

    /// Whether a command that said nothing did its work.
    private static func isTrusted(_ step: GitStep, in commands: [ShellCommand], report: GitReport, succeeded: Bool,
                                  pushFollows: Bool) -> Bool {
        let command = commands[step.index]
        guard !command.isConditional, command.before != .or, command.after != .background else { return false }
        guard succeeded else { return step.kind != .push && pushFollows && report.pushFailed }
        if decidesTheExit(step.index, in: commands) { return true }
        return !command.writesToFile && !report.denies(step.kind) && surelyRan(step.index, in: commands)
    }

    /// True when a failure here would have made the whole line fail.
    private static func decidesTheExit(_ index: Int, in commands: [ShellCommand]) -> Bool {
        let stopsOnError = commands[..<index].contains {
            $0.words.first == "set" && $0.words.count > 1 && $0.words[1].hasPrefix("-") && $0.words[1].contains("e")
        }
        return commands[index...].allSatisfy {
            $0.after == .and || $0.after == .edge || (stopsOnError && $0.after == .next)
        }
    }

    /// Commands that fail so seldom, or so loudly, that what follows their `&&` can be taken to have run.
    private static let steady: Set<String> = [
        "cat", "cd", "cp", "echo", "head", "ls", "mkdir", "mv", "printf", "rm", "sed", "tail", "touch", "wc",
    ]

    private static func surelyRan(_ index: Int, in commands: [ShellCommand]) -> Bool {
        var index = index
        while index > 0, commands[index].before == .and {
            index -= 1
            let words = commands[index].words
            let isTest = words[0] != "git" ? !steady.contains(words[0])
                : !Set(words).isDisjoint(with: ["--quiet", "--exit-code", "--check"]) && words.contains("diff")
            guard !isTest else { return false }
        }
        return commands[index].before != .or
    }
}

private enum GitKind { case commit, merge, push }

/// A `git commit`, `merge` or `push` of a shell line.
private struct GitStep {
    let index: Int
    let kind: GitKind
    let isQuiet: Bool
    let actions: [GitAction]

    init?(_ command: ShellCommand, at index: Int) {
        guard let (subcommand, rest) = Self.git(command) else { return nil }
        let values: String
        let harmless: Set<String>
        switch subcommand {
        case "commit":
            (kind, values, harmless) = (.commit, "mFCct", ["--dry-run", "--short", "--porcelain"])
        case "cherry-pick", "revert":
            (kind, values, harmless) = (.commit, "mXs", ["-n", "--no-commit", "--abort", "--quit", "--skip"])
        case "merge":
            (kind, values, harmless) = (rest.contains("--continue") ? .commit : .merge, "mFsX",
                                        ["--abort", "--quit", "--squash", "--no-commit"])
        case "push":
            (kind, values, harmless) = (.push, "o", ["-n", "--dry-run", "-d", "--delete"])
        default: return nil
        }
        let arguments = Arguments(rest, values: values)
        guard arguments.options.isDisjoint(with: harmless) else { return nil }
        self.index = index
        isQuiet = !arguments.options.isDisjoint(with: ["-q", "--quiet"])
        switch kind {
        case .commit: actions = [.committed]
        case .merge: actions = [.merged(arguments.names.first.flatMap(Self.branch))]
        case .push:
            let targets = arguments.names.dropFirst()
            if targets.contains(where: { $0.hasPrefix(":") }) { return nil }
            actions = targets.isEmpty ? [.pushed(to: nil)] : targets.map { target in
                .pushed(to: Self.branch(target.split(separator: ":").last.map(String.init) ?? target))
            }
        }
    }

    /// `git status` says "nothing to commit" too.
    static func printsStatus(_ command: ShellCommand) -> Bool {
        guard let (subcommand, rest) = git(command), subcommand == "status" else { return false }
        return !rest.contains { ["-s", "-sb", "--short"].contains($0) || $0.hasPrefix("--porcelain") }
    }

    private static func git(_ command: ShellCommand) -> (subcommand: String, rest: [String])? {
        guard command.words[0] == "git" || command.words[0].hasSuffix("/git") else { return nil }
        var rest = command.words.dropFirst()
        while let option = rest.first, option.hasPrefix("-") {
            rest = rest.dropFirst(["-C", "-c", "--git-dir", "--work-tree"].contains(option) ? 2 : 1)
        }
        return rest.first.map { ($0, Array(rest.dropFirst())) }
    }

    /// nil for a name the line leaves open.
    static func branch(_ name: String) -> String? {
        var name = name.drop { $0 == "+" }
        if name.hasPrefix("refs/heads/") { name = name.dropFirst("refs/heads/".count) }
        return name.isEmpty || name == "HEAD" || name.contains("$") ? nil : String(name)
    }
}

private struct Arguments {
    private static let longValues: Set<String> = [
        "--message", "--file", "--author", "--date", "--strategy", "--strategy-option", "--push-option", "--repo",
        "--into-name", "--template",
    ]

    var options: Set<String> = []
    var names: [String] = []

    /// `values`: the short options that take the next word when nothing follows them.
    init(_ words: [String], values: String) {
        var words = words[...]
        while let word = words.popFirst() {
            if word == "--" {
                names += words
                return
            }
            if !word.hasPrefix("-") || word == "-" {
                names.append(word)
            } else if word.hasPrefix("--") {
                options.insert(word)
                if Self.longValues.contains(word) { words = words.dropFirst() }
            } else {
                let letters = word.dropFirst()
                let last = letters.firstIndex(where: values.contains)
                for letter in last.map({ letters[...$0] }) ?? letters { options.insert("-\(letter)") }
                if let last, letters.index(after: last) == letters.endIndex { words = words.dropFirst() }
            }
        }
    }
}

/// What the line printed, as far as git's own words go.
private struct GitReport {
    private(set) var actions: [GitKind: [GitAction]] = [:]
    private(set) var pushFailed = false
    private var denied: Set<GitKind> = []

    func denies(_ kind: GitKind) -> Bool { denied.contains(kind) }

    init(_ output: String, statuses: Int) {
        var nothingToCommit = 0
        for line in output.split(whereSeparator: \.isNewline) {
            func says(_ starts: String...) -> Bool { starts.contains(where: line.hasPrefix) }
            if line.firstMatch(of: #/^\[[^\]]* [0-9a-f]{7,40}\] /#) != nil {
                actions[.commit, default: []].append(.committed)
            } else if says("Fast-forward", "Merge made by ") {
                actions[.merge, default: []].append(.merged(nil))
            } else if let pushed = line.firstMatch(
                of: /^ [ +*] (?:\[new (?:branch|tag|reference)\]|[0-9a-f]{7,40}\.{2,3}[0-9a-f]{7,40}) +(\S+) +-> (\S+)/) {
                // A fetch says `main -> origin/main`.
                if !pushed.2.hasSuffix("/" + pushed.1) {
                    actions[.push, default: []].append(.pushed(to: GitStep.branch(String(pushed.2))))
                }
            } else if says(" ! [", "error: failed to push", "error: src refspec") {
                pushFailed = true
                denied.insert(.push)
            } else if says("Everything up-to-date") {
                denied.insert(.push)
            } else if says("fatal:", "error:") {
                denied.formUnion([.commit, .merge, .push])
            } else if says("CONFLICT", "Already up to date") {
                denied.insert(.merge)
            } else if says("nothing to commit", "nothing added to commit", "no changes added to commit") {
                nothingToCommit += 1
            } else if line.contains("hook exited with") || line.contains("hook failed") {
                denied.formUnion([.commit, .push])
            }
        }
        if nothingToCommit > statuses { denied.insert(.commit) }
    }
}
