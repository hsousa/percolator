import Foundation
import PercolatorProtocol
import SwiftUI

extension JSONValue {
    /// Pretty-printed, key-sorted JSON; falls back to `String(describing:)` if encoding fails.
    var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return String(describing: self) }
        return text
    }
}

/// What `RawJSONTile` draws, shared with `RowHeightEstimator` (an Unrecognized output row, #587).
enum RawJSONTileMetrics {
    /// Inset around the tile's content, each side.
    static let padding = Spacing.m
    /// Gap between the caption and the JSON.
    static let spacing = Spacing.xs
    /// One line of `.caption` (the caption) and of `.caption.monospaced()` (the JSON) on macOS.
    static let captionHeight = 13.0
    static let lineHeight = 13.0
    /// The JSON scrolls past this height.
    static let maxBodyHeight = 160.0

    /// The tile's height for `lines` lines of JSON (long lines wrap: the tile only renders taller).
    static func height(lines: Int, captioned: Bool) -> Double {
        let body = min(Double(max(lines, 1)) * lineHeight, maxBodyHeight)
        return 2 * padding + (captioned ? captionHeight + spacing : 0) + body
    }
}

/// A compact solid tile with the raw JSON of something this build doesn't render.
struct RawJSONTile: View {
    let value: JSONValue
    var caption: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: RawJSONTileMetrics.spacing) {
            if let caption { Text(caption, bundle: .module).font(.caption).foregroundStyle(.secondary) }
            ScrollView(.vertical) {
                Text(verbatim: value.prettyPrinted).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: RawJSONTileMetrics.maxBodyHeight)
        }
        .textSelection(.enabled)
        .padding(RawJSONTileMetrics.padding)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}
