#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1439: every gallery row draws through the real paths, at Mac and iPhone width with their styles, light and dark:
/// drawn rows via their layout and `TranscriptDrawnCell`, request cards via the hosted SwiftUI `PendingQuestionRow`.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptGalleryRenderTests {
    struct Variant: Sendable, CustomTestStringConvertible {
        let style: TranscriptStyle
        /// The transcript column's width.
        let column: Double
        let appearance: NSAppearance.Name
        var testDescription: String { "\(style == .mac ? "Mac" : "iPhone") \(appearance.rawValue)" }
    }

    nonisolated static let variants: [Variant] = [(TranscriptStyle.mac, 760.0), (.touch, 390)].flatMap { style, column in
        [NSAppearance.Name.aqua, .darkAqua].map { Variant(style: style, column: column, appearance: $0) }
    }

    static let rows: [(entry: String, row: TranscriptRow)] = TranscriptGallery.entries(now: TranscriptGalleryTests.now)
        .flatMap { entry in entry.rows.map { (entry.name, $0) } }

    private static func context(_ variant: Variant) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: TranscriptColumn.contentWidth(forColumn: variant.column),
                                bodySize: variant.style.designBodySize, linkingFiles: false, style: variant.style)
    }

    /// Opaque-ish pixels the cell painted (every other pixel looked at).
    private static func paintedPixels(_ cell: NSView) throws -> Int {
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        var painted = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                painted += 1
            }
        }
        return painted
    }

    /// Each drawn row lays out with a height and paints something; a foldable one lays out both of its states.
    @Test(arguments: variants) func everyDrawnRowLaysOutAndPaints(_ variant: Variant) throws {
        let context = Self.context(variant)
        let pieces = TranscriptPieceCache()
        var folding = 0
        for (entry, row) in Self.rows {
            if case .pendingQuestion = row { continue }
            let layout = TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: pieces)
            #expect(layout.height > 0, "\(entry) \(row.id)")
            if let collapsed = layout.collapsedHeight {
                #expect(collapsed > 0 && collapsed < layout.height, "\(entry) \(row.id): \(collapsed) of \(layout.height)")
                folding += 1
            }
            // A fold's rows (a group, a call, the turn fold, #1508) lay out both states in one layout.
            if !layout.folds.isEmpty { folding += 1 }
            let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: variant.column, height: layout.height))
            cell.appearance = NSAppearance(named: variant.appearance)
            cell.show(layout)
            #expect(try Self.paintedPixels(cell) > 0, "\(entry) \(row.id) paints nothing")
        }
        #expect(folding > 0, "no fixture shows a collapsed and expanded row")
    }

    /// Each request card hosts its SwiftUI card with the variant's style, light and dark.
    @Test(arguments: variants) func everyRequestCardHosts(_ variant: Variant) async throws {
        let source = IncrementalTranscriptTests.Source([])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let host = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: true)
        var kinds = Set<String>()
        for (entry, row) in Self.rows {
            guard case .pendingQuestion(let pending) = row else { continue }
            kinds.formUnion(TranscriptGallery.keys(of: row))
            let hosting = NSHostingView(rootView: PendingQuestionRow(pending: pending, host: host)
                .environment(\.transcriptStyle, variant.style)
                .frame(width: TranscriptColumn.contentWidth(forColumn: variant.column)))
            hosting.appearance = NSAppearance(named: variant.appearance)
            let window = TestWindow(width: variant.column, height: 800)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.height > 100, "\(entry)")
            window.close()
        }
        #expect(kinds == ["request.approval", "request.question", "request.spawn", "request.held"])
        await session.stop()
    }
}
#endif
