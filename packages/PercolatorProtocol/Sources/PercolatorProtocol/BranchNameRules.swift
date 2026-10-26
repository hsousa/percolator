import Foundation

/// A client-side mirror of `git check-ref-format --branch` for a plain branch name, so a form can say what is
/// wrong before asking the daemon. The daemon stays authoritative: it asks git itself.
public enum BranchNameRules {
    public enum Violation: Sendable, Equatable, CustomStringConvertible {
        case empty
        case leadingDash
        case whitespace
        case controlCharacter
        case forbiddenCharacter(Character)
        case doubleDot
        case atBrace
        case justAt
        case head
        case leadingOrTrailingSlash
        case doubleSlash
        case componentStartsWithDot
        case componentEndsWithLock
        case trailingDot

        public var description: String {
            switch self {
            case .empty: "A branch name can't be empty."
            case .leadingDash: "A branch name can't start with \"-\"."
            case .whitespace: "A branch name can't contain spaces."
            case .controlCharacter: "A branch name can't contain control characters."
            case let .forbiddenCharacter(character): "A branch name can't contain \"\(character)\"."
            case .doubleDot: "A branch name can't contain \"..\"."
            case .atBrace: "A branch name can't contain \"@{\"."
            case .justAt: "A branch can't be named \"@\"."
            case .head: "A branch can't be named \"HEAD\"."
            case .leadingOrTrailingSlash: "A branch name can't start or end with \"/\"."
            case .doubleSlash: "A branch name can't contain \"//\"."
            case .componentStartsWithDot: "A part of a branch name can't start with \".\"."
            case .componentEndsWithLock: "A part of a branch name can't end with \".lock\"."
            case .trailingDot: "A branch name can't end with \".\"."
            }
        }
    }

    private static let forbidden: Set<Character> = ["~", "^", ":", "?", "*", "[", "\\"]

    /// The first rule `name` breaks, or nil when git would accept it.
    public static func violation(_ name: String) -> Violation? {
        if name.isEmpty { return .empty }
        if name.hasPrefix("-") { return .leadingDash }
        if name == "@" { return .justAt }
        if name == "HEAD" { return .head }
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7f { return .controlCharacter }
            // git forbids only bytes <= 0x20 and 0x7f: no-break and other Unicode spaces are fine.
            if scalar.value == 0x20 { return .whitespace }
            let character = Character(scalar)
            if forbidden.contains(character) { return .forbiddenCharacter(character) }
        }
        if name.contains("..") { return .doubleDot }
        if name.contains("@{") { return .atBrace }
        if name.hasPrefix("/") || name.hasSuffix("/") { return .leadingOrTrailingSlash }
        if name.contains("//") { return .doubleSlash }
        for component in name.split(separator: "/", omittingEmptySubsequences: false) {
            if component.hasPrefix(".") { return .componentStartsWithDot }
            if component.hasSuffix(".lock") { return .componentEndsWithLock }
        }
        if name.hasSuffix(".") { return .trailingDot }
        return nil
    }
}
