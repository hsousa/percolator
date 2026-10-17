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

/// A compact solid tile with the raw JSON of something this build doesn't render.
struct RawJSONTile: View {
    let value: JSONValue
    var caption: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let caption { Text(caption, bundle: .module).font(.caption).foregroundStyle(.secondary) }
            ScrollView(.vertical) {
                Text(verbatim: value.prettyPrinted).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        }
        .textSelection(.enabled)
        .padding(Spacing.m)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}
