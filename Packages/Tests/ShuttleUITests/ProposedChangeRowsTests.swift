import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

// See docs/notes/implementation-notes.md#edit-cards
@Suite struct ProposedChangeRowsTests {
    private static let folder = URL(fileURLWithPath: "/tmp/work")
    private static let line = DiffLine(kind: .added, text: "a")

    private static func file(_ effect: ProposedChange.Effect, note: String? = nil,
                             places: [[DiffLine]] = [[line]]) -> ProposedChangeRows {
        ProposedChangeRows.files([ProposedChange(path: "/tmp/work/a.md", effect: effect, note: note, places: places)],
                                 in: folder)[0]
    }

    @Test func theLabelSaysWhatHappensToTheFile() {
        #expect(Self.file(.edit).label == nil)
        #expect(Self.file(.create).label == "New file")
        #expect(Self.file(.create, places: []).label == "New empty file")
        #expect(Self.file(.overwrite).label == "Writes the whole file")
        #expect(Self.file(.overwrite, places: []).label == "Empties the file")
        #expect(Self.file(.delete).label == "Deletes file" && Self.file(.delete).removesFile)
        #expect(Self.file(.move(to: "/tmp/work/b.md"), note: "Changes every match").label
            == "Moves to b.md · Changes every match")
    }

    @Test func pathsAreShownFromTheFolder() {
        #expect(Self.file(.edit).path == "a.md")
        let outside = ProposedChange(path: NSHomeDirectory() + "/x.md", effect: .edit, places: [])
        #expect(ProposedChangeRows.files([outside], in: Self.folder)[0].path == "~/x.md")
        #expect(ProposedChangeRows.files([outside], in: nil)[0].path == "~/x.md")
    }

    @Test func separatePlacesAreSetApart() {
        let file = Self.file(.edit, places: [[Self.line], [DiffLine(kind: .removed, text: "b")]])
        #expect(file.rows.map(\.kind) == [.added, .gap, .removed])
        #expect(file.added == 1 && file.removed == 1)
        #expect(ProposedChangeRows.scrollHint([file]) == "2 lines. Scroll to read them all.")
        #expect(ProposedChangeRows.scrollHint([file, file]) == "2 files, 4 lines. Scroll to read them all.")
    }
}
