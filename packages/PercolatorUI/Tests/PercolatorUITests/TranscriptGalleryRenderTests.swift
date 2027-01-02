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

    private static let paintedPerTurn = 8

    @concurrent private nonisolated static func layouts(_ rows: [TranscriptRow], context: TranscriptLayoutContext) async -> [RowLayout] {
        let pieces = TranscriptPieceCache()
        return rows.map { TranscriptLayoutBuilder.layout($0, version: 1, context: context, pieces: pieces) }
    }

    /// Whether the cell painted an opaque-ish pixel (every other one looked at, up to the first: `colorAt` makes an
    /// `NSColor` per pixel, and counting them all was a third of a full run's main-thread time, #1543).
    private static func paints(_ cell: NSView) throws -> Bool {
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                return true
            }
        }
        return false
    }

    /// Each drawn row lays out with a height and paints something; a foldable one lays out both of its states.
    /// Rows lay out off the main actor, as the app's do, and paint `paintedPerTurn` at a time, so other main-actor tests
    /// get their turns (#1543).
    @Test(arguments: variants) func everyDrawnRowLaysOutAndPaints(_ variant: Variant) async throws {
        let drawn = Self.rows.filter { if case .pendingQuestion = $0.row { false } else { true } }
        let layouts = await Self.layouts(drawn.map(\.row), context: Self.context(variant))
        var folding = 0
        for (index, ((entry, row), layout)) in zip(drawn, layouts).enumerated() {
            if index.isMultiple(of: Self.paintedPerTurn) { await Task.yield() }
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
            #expect(try Self.paints(cell), "\(entry) \(row.id) paints nothing")
        }
        #expect(folding > 0, "no fixture shows a collapsed and expanded row")
    }

    /// Each request card hosts its SwiftUI card with the variant's style, light and dark.
    @Test(arguments: variants) func everyRequestCardHosts(_ variant: Variant) async throws {
        let source = IncrementalTranscriptTests.Source([])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        var models: [String: ProjectRequestModel] = [:]
        for case (_, .pendingQuestion(let question)) in Self.rows {
            if case .project(let pending) = question.payload { models[pending.id] = await ProjectRequestModelTests.Host().model(pending) }
        }
        let host = PendingQuestionHost(
            session: session, composerFocused: false, surfaceHasFocus: true, projectModel: { [models] in models[$0.id] })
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
        #expect(kinds == ["request.approval", "request.question", "request.spawn", "request.project", "request.mergeQueue"])
        await session.stop()
    }
}
#endif
