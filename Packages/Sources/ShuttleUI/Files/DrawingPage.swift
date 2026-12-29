import AppKit
import CryptoKit
import Foundation

/// A drawing as a web page of its own, with the look its host app gives it.
// See docs/notes/implementation-notes.md#drawings
nonisolated enum DrawingPage {
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("shuttle-drawings", isDirectory: true)

    /// False when the page can't be written or no browser takes it.
    @MainActor
    static func open(title: String, code: String) async -> Bool {
        guard let page = try? write(title: title, code: code, in: folder),
              let web = URL(string: "https://example.com"),
              let browser = NSWorkspace.shared.urlForApplication(toOpen: web) else { return false }
        let opened = try? await NSWorkspace.shared.open([page], withApplicationAt: browser,
                                                        configuration: NSWorkspace.OpenConfiguration())
        return opened != nil
    }

    static func write(title: String, code: String, in folder: URL) throws -> URL {
        let words = title.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        let digest = SHA256.hash(data: Data(code.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let name = [String(words.prefix(80)), digest].filter { !$0.isEmpty }.joined(separator: " ")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name + ".html")
        try Data(html(title: title, code: code).utf8).write(to: file, options: .atomic)
        return file
    }

    static func html(title: String, code: String) -> String {
        let name = title.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        let icons = code.contains(/\bti-[a-z]/) ? "<link rel=\"stylesheet\" href=\"\(iconFont)\">\n" : ""
        return """
            <!DOCTYPE html>
            <html lang="en">
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(name)</title>
            \(icons)<style>
            \(DrawingStyle.css)
            </style>
            <script>
            window.openLink = url => window.open(url, "_blank", "noopener");
            window.sendPrompt = () => alert("This button only works in the Claude app.");
            </script>
            </head>
            <body>
            <main>

            """ + code + "\n</main>\n</body>\n</html>\n"
    }

    private static let libraries = "https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com"

    /// The page's own scripts run, but it reaches nothing beyond pictures and the libraries drawings load.
    static let policy = """
        default-src 'none'; script-src 'unsafe-inline' \(libraries) https://esm.sh; \
        style-src 'unsafe-inline' \(libraries); font-src data: \(libraries); img-src data: blob: https:; \
        media-src data: blob:; form-action 'none'; base-uri 'none'
        """

    private static let iconFont =
        "https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.61.0/dist/tabler-icons.min.css"
}
