import AppKit
import SwiftUI
import Testing

@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct NativeSelectionSuppressorTests {
    @Test func tableAboveWalksTheSuperviewChain() {
        let table = NSTableView()
        let row = NSView()
        let cell = NSView()
        let probe = NSView()
        table.addSubview(row)
        row.addSubview(cell)
        cell.addSubview(probe)
        #expect(NativeSelectionSuppressor.table(above: probe) === table)
        #expect(NativeSelectionSuppressor.table(above: table) == nil)
        #expect(NativeSelectionSuppressor.table(above: NSView()) == nil)
    }

    @Test func probeSetsTheEnclosingTableToNoHighlight() {
        let table = NSTableView()
        table.selectionHighlightStyle = .regular
        let holder = NSView()
        table.addSubview(holder)
        let probe = NativeSelectionSuppressor.ProbeView()
        holder.addSubview(probe)
        probe.suppress()
        #expect(table.selectionHighlightStyle == .none)
        #expect(probe.hitTest(.zero) == nil)
        #expect(table.refusesFirstResponder)
    }
}
