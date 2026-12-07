import Foundation

/// "Cores per build" (#1299): the cap on a build's `XCSLOT_JOBS` in the `xcode` pool. Text form (env, `config.json`,
/// CLI, wire): `auto`, `all`, `fair` or a number.
public enum SlotsCoresPerBuild: Hashable, Sendable, Codable {
    /// Twice the fair share.
    case auto
    /// No cap.
    case all
    /// cores × weight / budget.
    case fair
    /// This many per unit of weight.
    case cores(Int)

    /// The numbers `cores` takes.
    public static let range = 1...1024

    /// Nil for anything else (a sign, a fraction, a number outside `range`).
    public init?(text: String) {
        switch text.trimmingCharacters(in: .whitespaces) {
        case "auto": self = .auto
        case "all": self = .all
        case "fair": self = .fair
        case let digits:
            guard digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let count = Int(digits), Self.range.contains(count) else {
                return nil
            }
            self = .cores(count)
        }
    }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(text: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not cores per build: \(text)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    public var text: String {
        switch self {
        case .auto: "auto"
        case .all: "all"
        case .fair: "fair"
        case .cores(let count): "\(count)"
        }
    }
}
