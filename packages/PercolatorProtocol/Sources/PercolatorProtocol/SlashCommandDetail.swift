import Foundation

/// One slash command with the text the composer's popover shows: a one-line description and an argument hint
/// (`<issue number>`). Both optional (Claude's init lists many commands without them). Added in 53 (#269).
public struct SlashCommandDetail: Codable, Hashable, Sendable {
    public static let maxDescriptionBytes = 300
    public static let maxHintBytes = 64

    public var name: String
    public var description: String?
    public var argumentHint: String?

    public init(name: String, description: String? = nil, argumentHint: String? = nil) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
    }

    /// Names follow `SlashCommandList` (a name it would skip is dropped whole), description and hint are made one line
    /// (`cleaned`: empty becomes nil) and cut to their byte caps on a character boundary, the first
    /// duplicate name wins, at most `SlashCommandList.maxCount`.
    public static func sanitized(_ details: [SlashCommandDetail]) -> [SlashCommandDetail] {
        var seen = Set<String>()
        var result: [SlashCommandDetail] = []
        for detail in details {
            guard result.count < SlashCommandList.maxCount else { break }
            guard let name = SlashCommandList.sanitized([detail.name]).first, seen.insert(name).inserted else { continue }
            result.append(SlashCommandDetail(
                name: name,
                description: cleaned(detail.description, maxBytes: maxDescriptionBytes),
                argumentHint: cleaned(detail.argumentHint, maxBytes: maxHintBytes)
            ))
        }
        return result
    }

    /// One line of text: every whitespace run (newlines and tabs included) becomes one space, other control (Cc) and
    /// format (Cf: bidi overrides, zero-width characters) scalars go, leading/trailing whitespace goes (also after the cut).
    private static func cleaned(_ text: String?, maxBytes: Int) -> String? {
        guard let text else { return nil }
        var flat = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            if properties.isWhitespace {
                pendingSpace = !flat.isEmpty
                continue
            }
            switch properties.generalCategory {
            case .control, .format: continue
            default: break
            }
            if pendingSpace {
                flat.append(" ")
                pendingSpace = false
            }
            flat.append(scalar)
        }
        var result = ""
        var bytes = 0
        for character in String(flat) {
            bytes += String(character).utf8.count
            if bytes > maxBytes { break }
            result.append(character)
        }
        while result.last?.isWhitespace == true { result.removeLast() }
        return result.isEmpty ? nil : result
    }
}
