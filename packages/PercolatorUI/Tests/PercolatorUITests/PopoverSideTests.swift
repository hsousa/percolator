@testable import PercolatorUI
import SwiftUI
import Testing

/// Popovers open on the side a shared view names, on both platforms (#1212): `arrowEdge` means the anchor's edge on
/// macOS and the popover's edge on iOS, so shared views pass `opening:` and never a raw `arrowEdge`.
@Suite(.timeLimit(.minutes(1))) struct PopoverSideTests {
    @Test func arrowEdgeOpensOnTheNamedSide() {
        #if os(macOS)
        let expected: [Edge: Edge] = [.top: .top, .bottom: .bottom, .leading: .leading, .trailing: .trailing]
        #else
        let expected: [Edge: Edge] = [.top: .bottom, .bottom: .top, .leading: .trailing, .trailing: .leading]
        #endif
        for (side, edge) in expected {
            #expect(PopoverSide.arrowEdge(opening: side) == edge, "opening \(side)")
        }
    }

    @Test func sharedViewsNeverPassARawArrowEdge() throws {
        let (offenders, scanned) = try HostedTestWaitGuardTests.lines(
            containing: ["arrowEdge:"], under: HostedTestWaitGuardTests.sourcesRoot) { $0 != "Platform.swift" }
        #expect(scanned > 50, "scanned only \(scanned) files")
        #expect(offenders.isEmpty, "use .popover(isPresented:opening:): \(offenders)")
    }
}
