import AVFoundation
import AppKit
import ShuttleCore
import SwiftUI
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#files-in-a-reply
nonisolated enum LocalFile {
    enum Medium { case image, audio, video }

    /// Whether a link names a file and not an address: a path, a `file:` URL or `name.swift:12`.
    static func isReference(_ destination: String) -> Bool {
        guard let first = destination.first, first != "#", first != "?", !destination.hasPrefix("//") else { return false }
        guard let match = destination.prefixMatch(of: /([A-Za-z][A-Za-z0-9+.\-]*):(.?)/) else { return true }
        return match.1.lowercased() == "file" || match.1.contains(".") && match.2.first?.isNumber == true
    }

    /// The file or folder a link names, in the first of `folders` that has it.
    static func resolve(_ destination: String, in folders: [URL]) -> URL? {
        if folders.isEmpty { return resolve(destination, in: nil) }
        return folders.lazy.compactMap { resolve(destination, in: $0) }.first
    }

    private static func resolve(_ destination: String, in folder: URL?) -> URL? {
        guard isReference(destination) else { return nil }
        let written = destination.hasPrefix("file:") ? URL(string: destination)?.path(percentEncoded: true) ?? "" : destination
        for path in [written, withoutLine(written)] {
            for path in [path, path.removingPercentEncoding ?? path] {
                let path = (path as NSString).expandingTildeInPath
                guard path.hasPrefix("/") || folder != nil, !path.isEmpty else { continue }
                let file = path.hasPrefix("/") ? URL(fileURLWithPath: path)
                    : URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL
                if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return file }
            }
        }
        return nil
    }

    static func namesALine(_ destination: String) -> Bool { withoutLine(destination) != destination }

    private static func withoutLine(_ path: String) -> String {
        path.replacing(/(#.*|(:\d+)+(-\d+)?)$/, with: "")
    }

    /// What Shuttle shows or plays itself.
    static func medium(of file: URL) -> Medium? {
        guard let type = type(of: file) else { return nil }
        if type.conforms(to: .image) { return decodableImages.contains(type.identifier) ? .image : nil }
        guard playable.contains(type.identifier) else { return nil }
        if type.conforms(to: .audio) { return .audio }
        return type.conforms(to: .movie) || type.conforms(to: .video) ? .video : nil
    }

    private static let decodableImages = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    private static let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))

    /// The system takes `.ts` for a video stream.
    private static func type(of file: URL) -> UTType? {
        let pathExtension = file.pathExtension.lowercased()
        if ["ts", "mts", "cts"].contains(pathExtension) { return .sourceCode }
        return pathExtension.isEmpty ? nil : UTType(filenameExtension: pathExtension)
    }

    /// False for whatever opening could run, install or send elsewhere, and for any type not known to be harmless.
    static func canOpen(_ link: URL) -> Bool {
        let file = link.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isAliasFileKey]),
              values.isAliasFile != true else { return false }
        if values.isDirectory == true, values.isPackage != true { return true }
        guard let type = type(of: file), harmless.contains(where: type.conforms), !harmful.contains(where: type.conforms),
              values.isDirectory == true || !FileManager.default.isExecutableFile(atPath: file.path(percentEncoded: false))
        else { return false }
        return true
    }

    private static let harmless: [UTType] = [.image, .audiovisualContent, .text, .compositeContent]
    private static let harmful = [.script, .executable, .application] + ["com.apple.mobileconfig"].compactMap { UTType($0) }

    /// Something made to be read or looked at, not a program's source or settings.
    static func isDocument(_ file: URL) -> Bool {
        guard let type = type(of: file) else { return false }
        return documents.contains(where: type.conforms) || type == .plainText
    }

    private static let documents: [UTType] = [.image, .audiovisualContent, .compositeContent, .html, .rtf,
                                              .commaSeparatedText, .tabSeparatedText]
        + ["net.daringfireball.markdown"].compactMap { UTType($0) }

    static func isText(_ file: URL) -> Bool { type(of: file)?.conforms(to: .text) == true && medium(of: file) == nil }

    /// Whether a reply that links to it hands it over: not source, settings or a folder it only cites.
    static func isHandedOver(_ file: URL) -> Bool {
        if isDocument(file) { return true }
        guard let type = type(of: file), !type.conforms(to: .text), !type.conforms(to: .propertyList) else { return false }
        let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory != true || values?.isPackage == true
    }

    static func open(_ file: URL, opens: Bool) {
        if opens {
            NSWorkspace.shared.open(file)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}

// MARK: - Clicks

@Observable
final class LocalFileOpener {
    /// The name of a file a click didn't find.
    var missing: String?
    @ObservationIgnored var folders: [URL] = []
    @ObservationIgnored var pictures: PictureFinder?
    @ObservationIgnored private let perform: (URL, _ opens: Bool) -> Void
    /// Made once: a new one would redraw every text that has links.
    @ObservationIgnored private(set) lazy var action = OpenURLAction { [weak self] url in
        self?.handle(url) == true ? .handled : .systemAction
    }

    init(perform: @escaping (URL, _ opens: Bool) -> Void = LocalFile.open) {
        self.perform = perform
    }

    /// False for an address, which is the system's to open.
    func handle(_ url: URL) -> Bool {
        let destination = url.absoluteString
        guard LocalFile.isReference(destination) else { return false }
        if let file = LocalFile.resolve(destination, in: folders) ?? pictures?.find(destination)?.fileURL {
            perform(file, LocalFile.canOpen(file))
        } else {
            missing = url.lastPathComponent.isEmpty ? destination : url.lastPathComponent
        }
        return true
    }
}

private struct OpensLocalFiles: ViewModifier {
    let folders: [URL]
    let pictures: PictureFinder?
    @State private var opener = LocalFileOpener()

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, opener.action)
            .environment(\.sessionFolders, folders)
            .environment(\.pictureFinder, pictures)
            .onChange(of: folders, initial: true) { opener.folders = folders }
            .onChange(of: pictures.map(ObjectIdentifier.init), initial: true) { opener.pictures = pictures }
            .alert("File not found", isPresented: Binding(get: { opener.missing != nil },
                                                          set: { if !$0 { opener.missing = nil } })) {
                Button("OK") {}
            } message: {
                Text(verbatim: "“\(opener.missing ?? "")” isn't there. It may have been moved, renamed or deleted.")
            }
    }
}

extension View {
    /// Links to files on this Mac work in `self`; those without a full path are in the first of `folders` that has them.
    /// `pictures` finds what is left of one whose file is gone.
    public func opensLocalFiles(in folders: [URL], pictures: PictureFinder? = nil) -> some View {
        modifier(OpensLocalFiles(folders: folders, pictures: pictures))
    }
}

extension EnvironmentValues {
    @Entry var sessionFolders: [URL] = []
    @Entry var pictureFinder: PictureFinder?
}
