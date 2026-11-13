#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Unrecognized output (`.notice`, drawn as `RawJSONTile`) is estimated from its JSON, no taller than the cell renders it and
/// close to it: a fixed one-line guess under a ~10-line tile drew rows over each other on reopen (#587).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NoticeRowHeightTests {
    private static let width = 700.0
    /// How far under the rendered height an estimate may fall.
    private static let tolerance = 12.0

    private func cellHeight(_ row: TranscriptRow) throws -> Double {
        let content = TranscriptCellContent(
            item: .row(row), version: 0, isLoadingOlder: false, rowState: nil, retry: nil, loadEarlier: {},
            openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(), report: nil
        )
        return try #require(TranscriptCell(rootView: content).fittingHeight(width: Self.width))
    }

    private func object(keys: Int) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: (0..<keys).map { ("key\($0)", JSONValue.string("value \($0)")) }))
    }

    private func check(_ value: JSONValue, _ label: String) throws {
        let row = TranscriptRow.notice(id: "n", value)
        let rendered = try cellHeight(row)
        let estimate = RowHeightEstimator.height(for: .row(row), width: Self.width)
        #expect(estimate <= rendered, "\(label): estimate \(estimate) > rendered \(rendered)")
        #expect(rendered - estimate <= Self.tolerance, "\(label): estimate \(estimate), rendered \(rendered)")
    }

    /// A `tool_progress`-like line: ~10 pretty-printed lines.
    @Test func aTenLineJSONValueEstimatesCloseUnderItsRenderedHeight() throws {
        let value = object(keys: 8)
        #expect(value.prettyPrinted.split(separator: "\n").count == 10)
        try check(value, "10 lines")
    }

    /// Past the tile's scroll cap the estimate stops growing with the JSON, as the tile does.
    @Test func aLongJSONValueEstimatesAtTheTileCap() throws {
        try check(object(keys: 60), "60 keys")
        try check(object(keys: 400), "400 keys")
    }

    /// The "Unsupported content" string notice and an empty object: one line of JSON.
    @Test func aOneLineValueEstimatesCloseUnderItsRenderedHeight() throws {
        try check(.string("Unsupported content: widget"), "string")
        try check(.object([:]), "empty object")
    }

    /// A row still at a short estimate clips its tall content to its own frame, never drawing over the rows below.
    @Test func aCellClipsItsContentToItsRow() {
        let cell = TranscriptCell(rootView: .empty)
        #expect(cell.clipsToBounds)
    }
}
#endif
