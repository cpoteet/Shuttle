import Foundation
import ShuttleCore

nonisolated struct OutputItem: Identifiable, Equatable {
    let url: URL
    let title: String
    /// The second line of a link: the page there, or the site when `title` is the page's.
    var detail: String?
    /// What the hover text says before the address.
    var hint: String?
    var hasTitle = false
    /// Its file is gone and no copy was kept.
    var isGone = false
    /// `url` is a picture from before the file was last written.
    var isEarlier = false
    /// The file it was handed over as, when `url` is a copy.
    var original: URL?
    var id: String { (original ?? url).absoluteString }
}

/// What the agent handed over: the newest reply or tool first, each in its own order.
nonisolated struct Outputs: Equatable {
    /// Files on this Mac, and pages a tool made.
    var files: [OutputItem] = []
    /// Addresses in replies.
    var links: [OutputItem] = []
}

// See docs/notes/implementation-notes.md#outputs
final class OutputsCollector {
    private struct Read {
        let length: Int
        let outputs: Outputs
    }

    /// What a reply hands over can change with the files and edits around it, so it is read again after each turn.
    private struct Moment: Equatable {
        let folders: [URL]
        let sentCount: Int
        let isRunning: Bool
    }

    private var moment: Moment?
    private var readReplies: [String: Read] = [:]
    private var readResults: [String: [OutputItem]] = [:]
    /// What searches call a page, by its address as `page(_:)` writes it.
    private var foundTitles: [String: String] = [:]
    private var readSearches: Set<String> = []

    func collect(_ items: [ThreadItem], folders: [URL], pictures: PictureFinder? = nil,
                 isRunning: Bool = false) -> Outputs {
        let sentCount = items.count { if case .user = $0 { true } else { false } }
        let moment = Moment(folders: folders, sentCount: sentCount, isRunning: isRunning)
        if moment != self.moment {
            self.moment = moment
            readReplies = [:]
            readResults = [:]
            foundTitles = [:]
            readSearches = []
        }
        var all = Outputs()
        let work = Work(items)
        let unfinishedID = isRunning ? items.last?.id : nil
        var nextSent: Date?
        for item in items.reversed() {
            switch item {
            case .assistant(let id, let text):
                guard item.id != unfinishedID else { continue }
                let found = outputs(ofReply: id, text, folders: folders, pictures: pictures, work: work,
                                    before: nextSent)
                all.files += found.files
                all.links += found.links
            case .tool(let call, let result?) where !result.isError:
                all.files += files(of: call, result, folders: folders)
                readTitles(of: call, result)
            case .user(let message):
                nextSent = message.sentAt ?? nextSent
            case .session(let line) where line.isIncoming:
                nextSent = line.at ?? nextSent
            case .tool, .thinking, .notice, .commandOutput, .session:
                break
            }
        }
        all.files = Self.uniqued(all.files)
        let pages = Set(all.files.map(\.id))
        all.links = Self.uniqued(all.links).filter { !pages.contains($0.id) }.map(titled)
        return all
    }

    private static func uniqued(_ items: [OutputItem]) -> [OutputItem] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }

    /// What tells a file this thread made from one it only cites.
    private struct Work {
        var start: Date?
        var changed: Set<String> = []

        init(_ items: [ThreadItem]) {
            for item in items {
                switch item {
                case .user(let message): start = start ?? message.sentAt
                case .session(let line) where line.isIncoming: start = start ?? line.at
                case .tool(_, let result): if let path = result?.fileChange?.path { changed.insert(path) }
                default: break
                }
            }
        }

        func made(_ file: URL, before end: Date?) -> Bool {
            if changed.contains(file.path(percentEncoded: false)) { return true }
            guard let start, let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            else { return false }
            return created >= start && end.map { created <= $0 } ?? true
        }
    }

    // MARK: - Titles

    private func readTitles(of call: ToolCall, _ result: ToolResult) {
        guard !result.pageTitles.isEmpty, readSearches.insert(call.id).inserted else { return }
        for (url, title) in result.pageTitles {
            let page = Self.page(url)
            if foundTitles[page] == nil { foundTitles[page] = PageTitle.cleaned(title, of: url) }
        }
    }

    private func titled(_ link: OutputItem) -> OutputItem {
        guard !foundTitles.isEmpty, let title = foundTitles[Self.page(link.url)] else { return link }
        return OutputItem(url: link.url, title: title, detail: Self.site(of: link.url), hint: title, hasTitle: true)
    }

    private static func page(_ url: URL) -> String {
        name(of: URL(string: String(url.absoluteString.prefix { $0 != "#" })) ?? url)
    }

    // MARK: - Tools

    private func files(of call: ToolCall, _ result: ToolResult, folders: [URL]) -> [OutputItem] {
        guard call.kind == .image || result.fileChange?.isNewFile == true || !result.outputs.isEmpty else { return [] }
        if let read = readResults[call.id] { return read }
        var found: [OutputItem] = []
        if call.kind == .image {
            found += result.images.compactMap { image in image.fileURL.map { OutputItem(url: $0, title: image.name) } }
        }
        if let change = result.fileChange, change.isNewFile, let file = LocalFile.resolve(change.path, in: folders),
           LocalFile.isDocument(file) {
            found.append(Self.item(file))
        }
        for output in result.outputs {
            switch output {
            case .file(let path, let copy):
                let name = (path as NSString).lastPathComponent
                if let file = LocalFile.resolve(path, in: folders) {
                    found.append(Self.item(file))
                } else if let picture = copy?.picture.fileURL {
                    found.append(OutputItem(url: picture, title: name, isEarlier: copy?.isEarlier == true,
                                            original: URL(fileURLWithPath: path)))
                } else {
                    found.append(OutputItem(url: URL(fileURLWithPath: path), title: name, isGone: true))
                }
            case .page(let url, let title): found.append(OutputItem(url: url, title: title))
            case .drawing: break
            }
        }
        readResults[call.id] = found
        return found
    }

    private static func item(_ file: URL) -> OutputItem { OutputItem(url: file, title: file.lastPathComponent) }

    // MARK: - Replies

    private func outputs(ofReply id: String, _ text: String, folders: [URL], pictures: PictureFinder?, work: Work,
                         before end: Date?) -> Outputs {
        let length = text.utf8.count
        if let read = readReplies[id], read.length == length { return read.outputs }
        let outputs = Self.read(text, folders: folders, pictures: pictures) { !LocalFile.isText($0) || work.made($0, before: end) }
        readReplies[id] = Read(length: length, outputs: outputs)
        return outputs
    }

    private static func read(_ text: String, folders: [URL], pictures: PictureFinder?,
                             isMade: (URL) -> Bool) -> Outputs {
        var outputs = Outputs()
        guard text.contains("](") || text.contains("://") else { return outputs }
        let prose = blanking(codeBlock, in: text)
        var links: [(place: Int, url: URL, words: String?)] = []
        let bare = NSMutableString(string: blanking(codeOrStars, in: prose))
        for (link, range) in MarkdownLinks.matches(in: prose) {
            let place = NSRange(range, in: prose)
            bare.replaceCharacters(in: place, with: String(repeating: " ", count: place.length))
            if LocalFile.isReference(link.destination) {
                if LocalFile.namesALine(link.destination) { continue }
                if let file = LocalFile.resolve(link.destination, in: folders) {
                    if LocalFile.isHandedOver(file), isMade(file) { outputs.files.append(item(file)) }
                } else if let copy = pictures?.find(link.destination), let file = copy.fileURL {
                    let path = link.destination.removingPercentEncoding ?? link.destination
                    let original = path.hasPrefix("file:") ? URL(string: link.destination) : URL(fileURLWithPath: path)
                    outputs.files.append(OutputItem(url: file, title: copy.name, original: original))
                }
            } else if let url = webURL(link.destination) {
                let words = link.title.replacing(/[*`]/, with: "").trimmingCharacters(in: .whitespaces)
                let saysMore = !words.isEmpty && words != name(of: url) && words != url.absoluteString
                links.append((place.location, url, saysMore ? words : nil))
            }
        }
        for match in detector?.matches(in: bare as String, range: NSRange(location: 0, length: bare.length)) ?? [] {
            guard let url = match.url.flatMap({ webURL($0.absoluteString) }) else { continue }
            links.append((match.range.location, url, nil))
        }
        links.sort { $0.place < $1.place }
        let words = Dictionary(links.compactMap { link in link.words.map { (link.url, $0) } },
                               uniquingKeysWith: { first, _ in first })
        outputs.links = links.map { webItem($0.url, words: words[$0.url]) }
        return outputs
    }

    private static func webItem(_ url: URL, words: String?) -> OutputItem {
        let site = site(of: url)
        if let title = PageTitle.inAddress(url) ?? (PageTitle.endsInRandomID(url) ? words : nil) {
            return OutputItem(url: url, title: title, detail: site, hint: words, hasTitle: true)
        }
        let path = name(of: url).dropFirst(site.count)
        return OutputItem(url: url, title: site, detail: path.isEmpty ? nil : String(path), hint: words)
    }

    private static let codeBlock = try? NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)")
    private static let codeOrStars = try? NSRegularExpression(pattern: "`[^`\\n]*`|\\*\\*")

    /// With what matches as spaces, so every place stays where it was.
    private static func blanking(_ pattern: NSRegularExpression?, in text: String) -> String {
        guard text.contains("`") || text.contains("**"), let pattern else { return text }
        let result = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            result.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        }
        return result as String
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func webURL(_ address: String) -> URL? {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil
        else { return nil }
        return url
    }

    private static func site(of url: URL) -> String { String(name(of: url).prefix { $0 != "/" }) }

    nonisolated static func name(of url: URL) -> String {
        url.absoluteString.replacing(/^https?:\/\/(www\.)?/.ignoresCase(), with: "").replacing(/\/$/, with: "")
    }
}
