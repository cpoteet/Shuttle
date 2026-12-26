import Foundation
import Testing
@testable import ShuttleUI

@Suite struct PageTitleTests {
    private static func title(_ address: String) throws -> String? {
        PageTitle.inAddress(try #require(URL(string: address)))
    }

    @Test(arguments: [
        ("https://example.com/en/articles/17154008-monthly-api-credits-for-all-plans", "Monthly API credits for all plans"),
        ("https://example.com/2026/07/03/release-party-schedule/", "Release party schedule"),
        ("https://example.com/t/announcing-a-new-plugin/1378186", "Announcing a new plugin"),
        ("https://example.com/article/4225734/simpler-and-clearer-code.html?ref=home#top", "Simpler and clearer code"),
        ("https://example.com/wiki/College_of_Radiology", "College of Radiology"),
        ("https://example.com/blog/what-changed-in-2026", "What changed in 2026"),
        ("https://example.com/p/how-we-built-it-3f2a9b1c7d4e", "How we built it"),
    ])
    func wordsInTheAddressAreATitle(_ address: String, _ expected: String) throws {
        #expect(try Self.title(address) == expected)
    }

    @Test(arguments: [
        "https://example.com", "https://example.com/pricing", "https://example.com/agent-sdk",
        "https://example.com/artifact/Rs8etMXK7MZuMT88ZtsN2z",
        "https://example.com/sections/35ebbbe6-a636-4e4d-b1fc-fe494ff2b3f7",
        "https://github.com/someone/a-plugin-for-everyone", "https://gist.github.com/someone/a-plugin-for-everyone",
        "http://localhost:3000/my-first-page",
    ])
    func anythingElseIsNot(_ address: String) throws {
        #expect(try Self.title(address) == nil)
    }

    @Test(arguments: [
        ("https://example.com/sections/35ebbbe6-a636-4e4d-b1fc-fe494ff2b3f7", true),
        ("https://example.com/artifact/Rs8etMXK7MZuMT88ZtsN2z/?from=list#part", true),
        ("https://example.com/artifact/FSAWXaPoHpAwuCzCpB8vZf", true),
        ("https://example.com/routines/trig_01Mo2r6Piqin5XJY4yvAb3MF", true),
        ("https://example.com/someone/status/2099881359502348630", true),
        ("https://example.com", false),
        ("https://example.com/plans/", false),
        ("https://example.com/iphone17pro", false),
        ("https://example.com/internationalization", false),
        ("https://example.com/t/90337", false),
        ("https://example.com/blog/swift-6.4-released", false),
        ("https://github.com/someone/app/commit/8a7f4faac7734ddba527fef94e942c38", false),
    ])
    func aRandomIDIsToldFromAWord(_ address: String, _ expected: Bool) throws {
        #expect(PageTitle.endsInRandomID(try #require(URL(string: address))) == expected)
    }

    @Test func aFoundTitleIsOneCleanLine() throws {
        let page = try #require(URL(string: "https://www.example.com/plans/"))
        #expect(PageTitle.cleaned("  Plans\n  and   pricing ", of: page) == "Plans and pricing")
        #expect(PageTitle.cleaned(" \n ", of: page) == nil)
        #expect(PageTitle.cleaned("https://www.example.com/plans/", of: page) == nil)
        #expect(PageTitle.cleaned("example.com/plans", of: page) == nil)
    }
}
