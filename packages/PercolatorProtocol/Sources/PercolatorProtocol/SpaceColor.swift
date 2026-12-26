import Foundation

/// A space's colour: `#RRGGBB`, from the palette projects use or a custom one (#1583). The six of 231 (#1579) keep their
/// names on the wire and on disk, so an app before 247 still shows them; it reads any other colour as gray.
public struct SpaceColor: Codable, Hashable, Sendable {
    /// Normalized (`TintHex.normalized`).
    public let hex: String

    public static let blue = SpaceColor(normalized: "#1C7ED6")
    public static let teal = SpaceColor(normalized: "#0CA678")
    public static let green = SpaceColor(normalized: "#2F9E44")
    public static let purple = SpaceColor(normalized: "#7048E8")
    public static let pink = SpaceColor(normalized: "#D6336C")
    public static let gray = SpaceColor(normalized: "#495057")

    private static let names: [(name: String, color: SpaceColor)] = [
        ("blue", .blue), ("teal", .teal), ("green", .green), ("purple", .purple), ("pink", .pink), ("gray", .gray),
    ]
    /// The colours every version with spaces knows: all a daemon before 247 can keep.
    public static let named: [SpaceColor] = names.map(\.color)

    private init(normalized: String) { hex = normalized }

    /// Nil when `hex` isn't `#RRGGBB`.
    public init?(hex: String) {
        guard let normalized = TintHex.normalized(hex) else { return nil }
        self.hex = normalized
    }

    var wireValue: String { Self.names.first { $0.color == self }?.name ?? hex }

    /// Anything but a known name or `#RRGGBB` reads as `gray`.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self.names.first { $0.name == raw }?.color ?? SpaceColor(hex: raw) ?? .gray
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}
