import SwiftUI

/// A `/command` written in a prompt (#1712): a candidate by its spelling alone, tinted where `KnownCommands` holds it. One
/// rule for the composer's field and the sent bubble.
struct CommandMention: Equatable, Sendable {
    /// UTF-16, the `/` included.
    var range: Range<Int>
    var mark: CommandMark

    /// The candidates in `text`: a word that is `/` and a name (a letter, then letters, digits, `-`, `_` or `:`, as
    /// `SlashCommandRouter`), opening and closing punctuation around it aside (`(/x),`, `**/x**`), so a path (`/usr/bin`,
    /// `/a.swift`) or `and/or` is none. Nothing inside the ranges in `code`.
    static func all(in text: String, outside code: [Range<Int>] = []) -> [CommandMention] {
        guard text.utf8.contains(UInt8(ascii: "/")) else { return [] }
        let units = Array(text.utf16)
        let code = code.sorted { $0.lowerBound < $1.lowerBound }
        var nextCode = 0
        var mentions: [CommandMention] = []
        var index = 0
        while index < units.count {
            while nextCode < code.count, code[nextCode].upperBound <= index { nextCode += 1 }
            if nextCode < code.count, code[nextCode].lowerBound <= index {
                index = code[nextCode].upperBound
                continue
            }
            guard units[index] == slash, startsWord(at: index, units) else {
                index += 1
                continue
            }
            var end = index + 1
            while end < units.count, isName(units[end], first: end == index + 1) { end += 1 }
            var rest = end
            while rest < units.count, closing.contains(units[rest]) { rest += 1 }
            // `run /x: …`, `_/x_`: the name's last `:` and `_` belong to the sentence.
            while end > index + 1, units[end - 1] == colon || units[end - 1] == underscore { end -= 1 }
            if end > index + 1, rest == units.count || isSpace(units[rest]) {
                let name = String(decoding: units[(index + 1)..<end], as: UTF16.self)
                mentions.append(CommandMention(range: index..<end, mark: CommandMark(
                    name: name, isFirstWord: index == 0 && (end == units.count || isSpace(units[end])))))
            }
            index = max(rest, index + 1)
        }
        return mentions
    }

    /// Whether only opening punctuation sits between `index` and the text's start or a space.
    private static func startsWord(at index: Int, _ units: [UInt16]) -> Bool {
        var before = index
        while before > 0, opening.contains(units[before - 1]) { before -= 1 }
        return before == 0 || isSpace(units[before - 1])
    }

    private static func isSpace(_ unit: UInt16) -> Bool { Unicode.Scalar(unit)?.properties.isWhitespace ?? false }

    private static func isName(_ unit: UInt16, first: Bool) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        if scalar.properties.isAlphabetic { return true }
        return !first && (scalar.properties.numericType != nil || nameMarks.contains(unit))
    }

    private static let slash = UInt16(UInt8(ascii: "/"))
    private static let colon = UInt16(UInt8(ascii: ":"))
    private static let underscore = UInt16(UInt8(ascii: "_"))
    private static let nameMarks = Set("-_:".utf16)
    private static let opening = Set("([{\"'*_~“‘«".utf16)
    private static let closing = Set(")]}\"'*_~.,;:!?…”’»".utf16)
}

/// A mention as a layout keeps it: whether it is tinted depends on the commands known when it is drawn.
struct CommandMark: Hashable, Sendable {
    var name: String
    /// The prompt's first word is exactly it: only then can it run one of the composer's own.
    var isFirstWord: Bool
}

/// The commands an agent's prompts are tinted for (#1712).
struct KnownCommands: Equatable, Sendable {
    /// The provider's (`SlashCommandSource.known`), matched exactly, anywhere in a prompt.
    var names: Set<String> = []
    /// The composer's own it can run now (`SlashCommandRouter.availableNames`), matched ignoring case, only as a
    /// prompt's first word: the router reads them nowhere else.
    var builtIn: Set<String> = []

    func contains(_ mark: CommandMark) -> Bool {
        let name = mark.name.lowercased()
        guard ComposerCommands.builtIn.contains(name) else { return names.contains(mark.name) }
        return mark.isFirstWord && (builtIn.contains(name) || names.contains(mark.name))
    }
}

extension EnvironmentValues {
    /// What a sent prompt's `/commands` are tinted for; the agent surface sets it.
    @Entry var knownCommands = KnownCommands()
}
