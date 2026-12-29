import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@Suite struct SiteIconTests {
    private let base = URL(string: "https://www.example.com/")!

    @Test func theBestNamedIconComesFirst() {
        let html = """
            <LINK rel="icon" href="/small.png" sizes="32x32"><link href='/big.png' rel='icon' sizes='192x192'>
            <link rel=mask-icon href=/mask.svg><link rel="stylesheet" href="/icon.css">
            <link rel="apple-touch-icon" href="https://cdn.example.com/touch.png?a=1&amp;b=2"><link rel="icon" href="http://x.test/plain.png">
            """
        #expect(SiteIcon.links(in: html, base: base).map(\.absoluteString) == [
            "https://cdn.example.com/touch.png?a=1&b=2", "https://www.example.com/big.png",
            "https://www.example.com/small.png",
        ])
    }

    private func fetch(_ icon: ToolServerIcon, _ answers: [String: String]) async -> (String?, [String]) {
        let asked = Mutex<[String]>([])
        let data = await SiteIcon.fetch(icon, isImage: { String(decoding: $0, as: UTF8.self).hasPrefix("image") }) { url in
            asked.withLock { $0.append(url.absoluteString) }
            return answers[url.absoluteString].map { (Data($0.utf8), url) }
        }
        return (data.map { String(decoding: $0, as: UTF8.self) }, asked.withLock { $0 })
    }

    @Test func aSitesNamedIconIsUsed() async {
        let (icon, _) = await fetch(.site("example.com"), [
            "https://example.com/": #"<link rel="icon" href="/a.png">"#, "https://example.com/a.png": "image a",
        ])
        #expect(icon == "image a")
    }

    @Test func aRefusedPageStillHasTheUsualPlaces() async {
        let (icon, asked) = await fetch(.site("example.com"), ["https://example.com/favicon.ico": "image f"])
        #expect(icon == "image f")
        #expect(asked == ["https://example.com/", "https://example.com/apple-touch-icon.png", "https://example.com/favicon.ico"])
    }

    @Test func aPageInPlaceOfAnIconIsNoIcon() async {
        let page = "<html></html>"
        let (icon, _) = await fetch(.site("example.com"), ["https://example.com/": page, "https://example.com/favicon.ico": page])
        #expect(icon == nil)
        #expect(await fetch(.app(path: "/A.app"), [:]).1.isEmpty)
    }
}
