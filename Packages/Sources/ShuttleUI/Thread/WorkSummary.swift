// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/TurnWorkSummary.swift, Apache License 2.0. Changed: counts by ToolKind, edits from FileChange, git actions, the agent's titles, Shuttle headline.

import Foundation
import ShuttleCore

public nonisolated struct WorkSummary: Equatable, Sendable {
    public let durationMs: Int?
    public let edited: [FileChange]
    public let reads: Int
    public let commands: Int
    public let searches: Int
    public let fetches: Int
    public let subagents: Int
    public let other: Int
    /// Failed or denied tools, counted in their kind as well.
    public let failures: Int
    public let gitActions: [GitAction]
    /// The agent's own words for the work, in order.
    public let titles: [String]

    public init(durationMs: Int?, edited: [FileChange], reads: Int, commands: Int, searches: Int, fetches: Int,
                subagents: Int, other: Int, failures: Int, gitActions: [GitAction] = [], titles: [String] = []) {
        self.durationMs = durationMs
        self.edited = edited
        self.reads = reads
        self.commands = commands
        self.searches = searches
        self.fetches = fetches
        self.subagents = subagents
        self.other = other
        self.failures = failures
        self.gitActions = gitActions
        self.titles = titles
    }

    /// Edit, question and plan calls add no count of their own; edits count through their `FileChange`.
    public init(items: [ThreadItem], durationMs: Int?, folders: [URL] = []) {
        var readPaths: Set<String> = []
        var unnamedReads = 0
        var counts: [ToolKind: Int] = [:]
        var failures = 0
        var gitActions: [GitAction] = []
        var titles: [String] = []
        for case .tool(let call, let result) in items where call.kind != .checklist {
            counts[call.kind, default: 0] += 1
            if call.kind == .read {
                if let path = call.filePath { readPaths.insert(path) } else { unnamedReads += 1 }
            }
            if let result, result.isError || result.refusedBy != nil { failures += 1 }
            gitActions += (result?.gitActions ?? []) + call.subagentGitActions
            if let title = call.workTitle { titles.append(title) }
        }
        self.init(durationMs: durationMs, edited: ChangedFiles.collect(items, in: folders),
                  reads: readPaths.count + unnamedReads,
                  commands: counts[.command] ?? 0, searches: counts[.search] ?? 0, fetches: counts[.fetch] ?? 0,
                  subagents: counts[.subagent] ?? 0, other: counts[.other] ?? 0, failures: failures,
                  gitActions: gitActions, titles: titles)
    }

    public var headline: String {
        var parts = titles
        if let durationMs { parts.append("Worked " + DurationText.format(milliseconds: durationMs)) }
        if !edited.isEmpty {
            let added = edited.reduce(0) { $0 + $1.added }
            let removed = edited.reduce(0) { $0 + $1.removed }
            parts.append("Edited \(Self.count(edited.count, "file")) +\(added) \u{2212}\(removed)")
        }
        if reads > 0 { parts.append("Read " + Self.count(reads, "file")) }
        if commands > 0 { parts.append(Self.count(commands, "command")) }
        if searches > 0 { parts.append(Self.count(searches, "search", plural: "searches")) }
        if fetches > 0 { parts.append(Self.count(fetches, "fetch", plural: "fetches")) }
        if subagents > 0 { parts.append(Self.count(subagents, "subagent")) }
        if other > 0 { parts.append(Self.count(other, "other tool")) }
        return (parts + Self.parts(of: gitActions)).joined(separator: " · ")
    }

    /// "Committed", "Merged side" and "Pushed to main", for whichever happened.
    static func parts(of gitActions: [GitAction]) -> [String] {
        let commits = gitActions.count(where: { $0 == .committed })
        let merged = gitActions.compactMap { if case .merged(let branch) = $0 { branch ?? "" } else { nil } }
        let pushed = gitActions.compactMap { if case .pushed(let branch) = $0 { branch ?? "" } else { nil } }
        func part(_ verb: String, _ link: String, _ branches: [String]) -> String? {
            var seen: Set<String> = [""]
            let names = branches.filter { seen.insert($0).inserted }.joined(separator: ", ")
            return branches.isEmpty ? nil : names.isEmpty ? verb : verb + link + names
        }
        return [commits == 0 ? nil : commits == 1 ? "Committed" : "\(commits) commits",
                part("Merged", " ", merged), part("Pushed", " to ", pushed)].compactMap { $0 }
    }

    private static func count(_ n: Int, _ noun: String, plural: String? = nil) -> String {
        "\(n) \(n == 1 ? noun : plural ?? noun + "s")"
    }
}
