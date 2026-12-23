import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Compare's cards (#1430): the diff view's file, and the words for one without lines.
@Suite(.timeLimit(.minutes(1))) struct PanelComparePresentationTests {
    @Test func aFileDrawsItsHunksUnderAHashOfItsVersion() {
        let hunk = DiffHunk(header: "@@ -0,0 +1,1 @@", oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, lines: [
            DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 1, text: "a"),
        ])
        let change = PanelFileChange(path: "a.js", status: .added, hunks: [hunk])
        let file = PanelComparePresentation.diffFile(change, version: "v1")
        #expect(file.path == "a.js" && file.hunks == [hunk])
        #expect(file.hash != PanelComparePresentation.diffFile(change, version: "v2").hash)
        #expect(PanelComparePresentation.note(change) == nil)
    }

    @Test func aFileWithoutLinesSaysWhy() {
        let binary = PanelComparePresentation.note(PanelFileChange(path: "a.png", status: .modified, isBinary: true))
        let large = PanelComparePresentation.note(PanelFileChange(path: "b", status: .modified, tooLarge: true))
        #expect(binary?.contains("Binary") == true && large == DiffCollapseReason.tooLarge.label)
    }
}
