import Foundation
import Testing
@testable import ShuttleCore

struct CatalogTests {
    private static func option(_ id: String, resolvedID: String?) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: resolvedID, effortLevels: [],
                    supportsFast: false, isRecommended: false)
    }

    private static let catalog = EngineCatalog(
        current: [option("opus", resolvedID: "claude-opus-5-5"), option("sonnet", resolvedID: "claude-sonnet-5-5")],
        more: [option("claude-opus-4-8", resolvedID: "claude-opus-4-8")],
        commands: [])

    @Test func modelMatchingUsesResolvedID() {
        #expect(Self.catalog.model(matching: "claude-opus-5-5")?.id == "opus")
    }

    @Test func modelMatchingFallsBackToID() {
        #expect(Self.catalog.model(matching: "claude-opus-4-8")?.id == "claude-opus-4-8")
        #expect(Self.catalog.model(matching: "sonnet")?.id == "sonnet")
    }

    @Test func modelMatchingAcceptsASuffixedID() {
        #expect(Self.catalog.model(matching: "claude-sonnet-5-5[1m]")?.id == "sonnet")
    }

    @Test func modelMatchingNeverTakesALongerID() {
        #expect(Self.catalog.model(matching: "claude-opus-5") == nil)
        #expect(Self.catalog.model(matching: nil) == nil)
        #expect(Self.catalog.model(matching: "") == nil)
    }

    @Test func modelMatchingNeedsABoundaryAfterTheResolvedID() {
        let older = EngineCatalog(current: [], more: [Self.option("claude-opus-5", resolvedID: "claude-opus-5")], commands: [])
        #expect(older.model(matching: "claude-opus-5-5") == nil)
        #expect(older.model(matching: "claude-opus-55") == nil)
        #expect(older.model(matching: "claude-opus-5[1m]")?.id == "claude-opus-5")
        #expect(Self.catalog.model(matching: "claude-opus-4-8-20260101") == nil)
    }
}
