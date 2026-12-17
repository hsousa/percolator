import CoreGraphics
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TreeRowGeometryTests {
    private static func row(_ kind: FileEntry.Kind, depth: Int, expanded: Bool = false) -> FileTreeModel.Row {
        FileTreeModel.Row(
            path: "a", name: "a", depth: depth, kind: kind, size: nil, ignored: false, isExpanded: expanded, isLoading: false,
            failure: nil, mark: nil, isDeleted: false
        )
    }

    @Test func filesNamesStartAtOneXWhateverTheIcon() {
        for depth in 0...3 {
            let insets = [
                FileTreeRow.nameInset(of: Self.row(.dir, depth: depth)),
                FileTreeRow.nameInset(of: Self.row(.dir, depth: depth, expanded: true)),
                FileTreeRow.nameInset(of: Self.row(.file, depth: depth)),
                FileTreeRow.nameInset(of: Self.row(.symlink, depth: depth)),
            ]
            #expect(Set(insets).count == 1, "depth \(depth): \(insets)")
        }
    }

    @Test func theSlotIsTheSharedMarkSlotAndFollowsTheTextSize() {
        #expect(TreeRowGeometry.files().slot == BaseTokens.markSlot)
        #expect(TreeRowGeometry.diff().slot == BaseTokens.markSlot)
        let base = FileTreeRow.nameInset(of: Self.row(.file, depth: 1))
        let bigger = FileTreeRow.nameInset(of: Self.row(.file, depth: 1), slot: BaseTokens.markSlot + 6)
        #expect(bigger - base == 6)
    }

    @Test func theInsetIsIndentDisclosureSlotAndGaps() {
        let geometry = TreeRowGeometry.files()
        let expected: CGFloat = 2 * 14 + 12 + 6 + 20 + 6
        #expect(geometry.nameInset(depth: 2) == expected)
        #expect(geometry.nameInset(depth: 1) - geometry.nameInset(depth: 0) == geometry.indent)
    }

    @Test func diffFolderAndFileNamesLineUp() {
        let geometry = TreeRowGeometry.diff()
        let expected: CGFloat = 12 + 10 + 4 + 20 + 4
        #expect(geometry.nameInset(depth: 1) == expected)
    }
}
