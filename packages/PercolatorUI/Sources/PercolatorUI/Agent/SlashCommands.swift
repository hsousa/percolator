import Foundation

/// Pure rules for the composer's slash-command popover.
enum SlashCommands {
    /// The word after the slash while the whole field is a single `/word`; nil otherwise.
    static func query(in text: String) -> String? {
        guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
        return String(text.dropFirst())
    }

    /// Case-insensitive prefix matches first, then substring matches, each alphabetical, without duplicates.
    static func matches(for query: String, in commands: [String]) -> [String] {
        let unique = Array(Set(commands)).sorted()
        guard !query.isEmpty else { return unique }
        let lowered = query.lowercased()
        let prefix = unique.filter { $0.lowercased().hasPrefix(lowered) }
        let rest = unique.filter { !$0.lowercased().hasPrefix(lowered) && $0.lowercased().contains(lowered) }
        return prefix + rest
    }

    static func completing(_ text: String, with command: String) -> String { "/\(command) " }

    /// The popover's rows for `query`: the composer's available native commands first, then the provider's `commands` (a
    /// name that is native shows once, as native), each group in `matches(for:in:)` order. `provider` is the provider id the
    /// non-native rows are marked with.
    static func entries(for query: String, provider: String, commands: [String], native: [String]) -> [SlashCommandEntry] {
        let taken = Set(native)
        let own = matches(for: query, in: native).map { SlashCommandEntry(name: $0, isNative: true) }
        let theirs = matches(for: query, in: commands.filter { !taken.contains($0) }).map {
            SlashCommandEntry(name: $0, isNative: false, provider: provider)
        }
        return own + theirs
    }
}

/// One row of the slash-command popover.
struct SlashCommandEntry: Equatable, Identifiable {
    let name: String
    /// The composer runs it itself (marked in the popover).
    let isNative: Bool
    /// The provider id a non-native command comes from.
    var provider = "claude"
    /// What the popover exposes to accessibility: `builtIn` or the provider id.
    var accessibilityValue: String { isNative ? "builtIn" : provider }
    var id: String { name }
}
