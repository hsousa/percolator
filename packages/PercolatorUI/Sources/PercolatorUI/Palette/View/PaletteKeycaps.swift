import SwiftUI

/// A shortcut as keys, the same everywhere in the palette (rows, the ⌘K menu, the footer): one cap per modifier (⌘ ⇧ ⌥ ⌃)
/// and one for the rest ("N", "↵", "F12"), in the regular face (the monospaced one draws ↵ tiny and runs keys together).
public struct PaletteKeycaps: View {
    let keys: String

    public init(keys: String) {
        self.keys = keys
    }

    private static let modifiers: Set<Character> = ["⌘", "⇧", "⌥", "⌃"]

    /// "⇧⌘N" -> ["⇧", "⌘", "N"]; "⌘↵" -> ["⌘", "↵"].
    public static func caps(_ keys: String) -> [String] {
        let leading = keys.prefix { modifiers.contains($0) }
        let rest = String(keys.dropFirst(leading.count))
        return leading.map(String.init) + (rest.isEmpty ? [] : [rest])
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Self.caps(keys).enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys)
    }
}
