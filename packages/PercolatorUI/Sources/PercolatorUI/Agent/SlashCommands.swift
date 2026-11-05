import Foundation
import SwiftUI

/// The `/command` token the caret is in: what the popover completes and what a pick replaces.
struct SlashToken: Equatable {
    /// The whole token (`/` included), in the text it was found in.
    let range: Range<String.Index>
    /// The part after the `/` up to the caret: typing inside a word completes against its prefix.
    let query: String
    /// The token is the entire text (no other text in the field): only then may Return run a command.
    let isWholeField: Bool
}

/// Pure rules for the composer's slash-command popover.
enum SlashCommands {
    /// The token at `caret` in `text` (#269): the maximal run of non-whitespace around the caret (caret inside it or
    /// right after its last character), starting with `/` at the start of the text or after whitespace (so `a/b`, URLs,
    /// `and/or` never count), with no other `/` in it (paths such as `/usr/bin`, `//`), the caret after its `/`. nil
    /// otherwise, and for a caret outside `text` (a stale selection never crashes: indices are bounds-checked and
    /// rounded down to a character).
    static func token(in text: String, caret: String.Index) -> SlashToken? {
        guard caret >= text.startIndex, caret <= text.endIndex else { return nil }
        // Rounds a mid-character index (a selection from another encoding) down to its character.
        let caret = caret == text.endIndex ? caret : text.index(caret, offsetBy: 0)
        var start = caret
        while start > text.startIndex {
            let previous = text.index(before: start)
            if text[previous].isWhitespace { break }
            start = previous
        }
        var end = caret
        while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
        guard start < end, text[start] == "/", caret > start else { return nil }
        let body = text.index(after: start)
        guard !text[body..<end].contains("/") else { return nil }
        return SlashToken(
            range: start..<end, query: String(text[body..<caret]),
            isWholeField: start == text.startIndex && end == text.endIndex)
    }

    /// The token at the field's caret (model offsets, converted by `ComposerSelection.indexRange`; nil = none known yet:
    /// the end of the text); a real selection (a non-empty range) has none.
    static func token(in text: String, selection: ComposerSelection?) -> SlashToken? {
        guard let selection else { return token(in: text, caret: text.endIndex) }
        guard selection.range.isEmpty else { return nil }
        return token(in: text, caret: selection.indexRange(in: text).lowerBound)
    }

    /// The field once `command` is completed: `/command ` (the space ends the `/word`, so the popover goes).
    static func completing(_ command: String) -> String { "/\(command) " }

    /// `text` with `token` replaced by `/command` and one space after it (an existing space right after the token is
    /// kept, not doubled; a newline or the end gets one), and the caret just after that space.
    static func replacing(_ token: SlashToken, in text: String, with command: String) -> (text: String, caret: String.Index) {
        let after = text[token.range.upperBound...]
        let head = String(text[..<token.range.lowerBound]) + completing(command)
        let rest = after.first == " " ? after.dropFirst() : after
        let result = head + rest
        return (result, result.utf8.index(result.startIndex, offsetBy: head.utf8.count))
    }
}
