#if os(macOS)
import AppKit

/// Rows changing height, the table's side: the core decides (`TranscriptHostCore+Scrolling`); the table animates.
extension TranscriptTableCoordinator {
    /// The rows' animation timing: ease-out.
    static var heightTiming: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1) }

    /// `TranscriptHostCore.changeHeights` for table rows (row 0: the top spacer).
    func changeHeights(_ tableRows: IndexSet, duration: Double = 0, toggled: Bool = false, collapses: [String: Double] = [:],
                       slides: Bool = false, keepsBottom: Bool = false) {
        let items = IndexSet(tableRows.filter { $0 > 0 }.map { $0 - 1 })
        core.changeHeights(items, includingTop: tableRows.contains(0), duration: duration, toggled: toggled,
                           collapses: collapses, slides: slides, keepsBottom: keepsBottom)
    }

    func runHeightPass() { core.runHeightPass() }
}
#endif
