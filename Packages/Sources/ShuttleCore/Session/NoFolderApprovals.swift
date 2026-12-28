import Foundation

// See docs/notes/implementation-notes.md#approvals-without-a-folder
public enum NoFolderApprovals {
    /// The answer that sends a save to another folder. Only a tool request of the session's own agent can take it.
    public static func save(in folder: URL) -> ApprovalDecision {
        .deny(message: "Save it in this folder instead: \(folder.path)", interrupt: false)
    }

    static func adjusted(_ request: ApprovalRequest, ownFolder: URL, modes: [String]) -> ApprovalRequest {
        var kind = request.kind
        var place: SavePlace?
        switch request.kind {
        case .questions, .subSession:
            return request
        case .plan(let text, let approvals):
            kind = .plan(text: text, approvals: approvals.filter { modes.contains($0.modeID) })
        case .tool(let name, let summary, let detail, _, _):
            let files = request.toolKind == .edit ? request.files : []
            let paths = files.map { FilePath.full($0, in: ownFolder.path) }
            let shown = paths.isEmpty ? summary : paths.joined(separator: "\n")
            let repeats = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
                == shown.trimmingCharacters(in: .whitespacesAndNewlines)
            kind = .tool(name: name, summary: shown, detail: repeats ? nil : detail, sessionRule: nil, switchMode: nil)
            place = switch request.toolKind {
            case .command: .command
            case .edit where !paths.isEmpty && paths.allSatisfy(FilePath.isFile): .existingFile
            case .edit: files.contains { FilePath.leads($0, into: ownFolder.path) } ? .ownFolder : .file
            default: nil
            }
        }
        return ApprovalRequest(id: request.id, toolCallID: request.toolCallID, kind: kind,
                               requester: request.requester, toolKind: request.toolKind, files: request.files,
                               changes: request.changes.map { full($0, in: ownFolder.path) }, place: place,
                               link: request.link, takesNote: request.takesNote, isInput: request.isInput)
    }

    private static func full(_ change: ProposedChange, in folder: String) -> ProposedChange {
        let effect: ProposedChange.Effect = if case .move(let target) = change.effect {
            .move(to: FilePath.full(target, in: folder))
        } else {
            change.effect
        }
        return ProposedChange(path: FilePath.full(change.path, in: folder), effect: effect, note: change.note,
                              places: change.places)
    }

    static func adjusted(_ decision: ApprovalDecision, modes: [String]) -> ApprovalDecision {
        switch decision {
        case .allowForSession: .allow
        case .allowAndSetMode(let mode) where !modes.contains(mode): .allow
        case .allow, .allowAndSetMode, .deny, .answer: decision
        }
    }
}

// See docs/notes/implementation-notes.md#approvals-without-a-folder
private enum FilePath {
    /// `path` as an absolute one without "." and "..", links left alone.
    static func full(_ path: String, in folder: String) -> String {
        let parts = absolute(path, in: folder).split(separator: "/").reduce(into: [Substring]()) { parts, part in
            switch part {
            case ".": break
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Whether writing to `path` could land in `folder`, with ".." taken either before or after links.
    static func leads(_ path: String, into folder: String) -> Bool {
        let target = real(folder)
        let ignoresCase = !isCaseSensitive(target)
        return [full(path, in: folder), absolute(path, in: folder)].contains {
            let parts = real($0).split(separator: "/")
            let folderParts = target.split(separator: "/")
            return parts.count >= folderParts.count && zip(parts, folderParts).allSatisfy { part, folderPart in
                part == folderPart || (ignoresCase && part.caseInsensitiveCompare(folderPart) == .orderedSame)
            }
        }
    }

    static func isFile(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
    }

    private static func absolute(_ path: String, in folder: String) -> String {
        path.hasPrefix("/") ? path : folder + "/" + path
    }

    /// Follows every link, also where the last parts don't exist yet.
    private static func real(_ path: String, linksLeft: Int = 32) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            let resolvedPath = String(cString: resolved)
            let values = try? URL(fileURLWithPath: resolvedPath).resourceValues(forKeys: [.canonicalPathKey])
            return values?.canonicalPath ?? resolvedPath
        }
        let parts = path.split(separator: "/")
        guard let name = parts.last else { return "/" }
        let parent = "/" + parts.dropLast().joined(separator: "/")
        if linksLeft > 0, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            return real(absolute(target, in: parent), linksLeft: linksLeft - 1)
        }
        let realParent = real(parent, linksLeft: linksLeft)
        switch name {
        case ".": return realParent
        case "..": return (realParent as NSString).deletingLastPathComponent
        default: return realParent == "/" ? "/" + name : realParent + "/" + name
        }
    }

    private static func isCaseSensitive(_ path: String) -> Bool {
        var existing = URL(fileURLWithPath: path)
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            existing.deleteLastPathComponent()
        }
        let values = try? existing.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames ?? false
    }
}
