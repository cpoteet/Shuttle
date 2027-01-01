import Foundation
import ShuttleCore
import Testing

struct ShuttleLinksTests {
    private static let website = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "website", directoryHint: .isDirectory)

    @Test(arguments: [ShuttleLinks.help, ShuttleLinks.shortcuts, ShuttleLinks.whatsNew, ShuttleLinks.setup])
    func leadsToAPartOfTheWebsite(_ link: URL) throws {
        let page = try String(contentsOf: Self.website.appending(path: link.lastPathComponent), encoding: .utf8)
        if let part = link.fragment() {
            #expect(page.contains("id=\"\(part)\""))
        }
    }
}
