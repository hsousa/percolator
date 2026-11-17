#if os(macOS)
import AppKit
import SwiftUI
@testable import PercolatorUI

extension TranscriptTableCoordinator {
    /// No shown row's view holds a SwiftUI hosting root (ADR 0014, #742): every row is a drawn cell, Load earlier or a
    /// placeholder waiting for its layout.
    var showsNoHostingRoot: Bool {
        guard let tableView else { return true }
        var hosted = false
        tableView.enumerateAvailableRowViews { rowView, _ in
            guard let view = rowView.view(atColumn: 0) as? NSView else { return }
            if !(view is TranscriptDrawnCell || view is TranscriptLoadEarlierCell || view is TranscriptPlaceholderCell)
                || Self.containsHostingView(view) {
                hosted = true
            }
        }
        return !hosted
    }

    private static func containsHostingView(_ view: NSView) -> Bool {
        if String(describing: type(of: view)).contains("NSHostingView") { return true }
        return view.subviews.contains { containsHostingView($0) }
    }
}
#endif
