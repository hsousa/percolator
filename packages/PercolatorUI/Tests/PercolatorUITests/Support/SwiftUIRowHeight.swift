#if os(macOS)
import AppKit
import SwiftUI
@testable import PercolatorUI

/// A transcript row's SwiftUI view (`TranscriptRowView`, what the iOS stack shows) measured at `width` as one hosting root
/// with actions on, its insets and `Spacing.xxl` sides: what the Mac table's hosting cell did before #742.
@MainActor
enum SwiftUIRowHeight {
    static func height(_ row: TranscriptRow, width: Double, rowState: TranscriptRowState? = nil) -> Double {
        let view = TranscriptRowView(row: row, retry: nil).id(row.id)
            .padding(.horizontal, Spacing.xxl)
            .padding(.vertical, TranscriptRowInsets.vertical(for: .row(row)))
            .contentColumn(alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.transcriptRowState, rowState)
            .environment(\.messageActionContext, MessageActionContext())
            .environment(\.messageActionsEnabled, true)
            .environment(\.capsProseWidth, true)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return Double(controller.sizeThatFits(in: CGSize(width: width, height: 0)).height)
    }
}
#endif
