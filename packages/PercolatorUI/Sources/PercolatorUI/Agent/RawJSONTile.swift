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

/// What `RawJSONTile` draws, shared with the drawn tile (`CardRowLayout.notice`, an Unrecognized output row, #587).
enum RawJSONTileMetrics {
    /// Inset around the tile's content, each side.
    static let padding = Spacing.m
    /// Gap between the caption and the JSON.
    static let spacing = Spacing.xs
    /// The JSON scrolls past this height.
    static let maxBodyHeight = 160.0
}

/// A compact solid tile with the raw JSON of something this build doesn't render. Text is primary: secondary misses
/// 4.5:1 on the light tile (#813).
struct RawJSONTile: View {
    let value: JSONValue
    var caption: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: RawJSONTileMetrics.spacing) {
            if let caption { Text(caption, bundle: .module).font(.caption) }
            ScrollView(.vertical) {
                Text(verbatim: value.prettyPrinted).font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: RawJSONTileMetrics.maxBodyHeight)
        }
        .textSelection(.enabled)
        .padding(RawJSONTileMetrics.padding)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}
