/// The composer field's selection in model UTF-16 offsets (tokens as `[Image #n]`); an empty range is a caret (#270). The
/// composer's string code (`SlashCommands`, `ComposerTokenInsertion`, attach, restore, picks) works on `String.Index`es:
/// `indexRange(in:)` and `init(_:in:)` convert.
struct ComposerSelection: Equatable {
    var range: Range<Int>
}

extension ComposerSelection {
    init(_ range: Range<String.Index>, in text: String) {
        let utf16 = text.utf16
        let lower = utf16.distance(from: utf16.startIndex, to: range.lowerBound)
        self.init(range: lower..<(lower + utf16.distance(from: range.lowerBound, to: range.upperBound)))
    }

    init(insertionPoint: String.Index, in text: String) { self.init(insertionPoint..<insertionPoint, in: text) }

    /// A caret after the last character.
    static func end(of text: String) -> ComposerSelection { ComposerSelection(range: text.utf16.count..<text.utf16.count) }

    /// The range in `text`: offsets past the end (a selection from an older text) clamp to it, offsets inside a character
    /// (a surrogate half, a joined emoji) round down to its start, so the result is always valid in `text`.
    func indexRange(in text: String) -> Range<String.Index> {
        let lower = Self.index(range.lowerBound, in: text)
        return lower..<max(lower, Self.index(range.upperBound, in: text))
    }

    private static func index(_ offset: Int, in text: String) -> String.Index {
        let utf16 = text.utf16
        guard offset > 0 else { return text.startIndex }
        guard offset < utf16.count else { return text.endIndex }
        var index = utf16.index(utf16.startIndex, offsetBy: offset)
        while String.Index(index, within: text) == nil { index = utf16.index(before: index) }
        return index
    }
}

/// Keys the field hands to `onKey` before acting on them (slash popover); `true` = handled.
/// `softReturn`: the iOS on-screen keyboard's Return (no modifiers, never sends: Send is the button). `history`: a bare
/// ↑ (`older`) or ↓ the popover left, with where the caret is (#613, `ComposerHistory`).
/// `optionReturn`: ⌥Return, send after the running turn (#1512). `commandReturn`: ⌘Return, start New Session in the background.
enum ComposerKey: Hashable {
    case up, down, tab, backTab, escape, returnKey, softReturn, optionReturn, commandReturn
    case history(older: Bool, caret: ComposerCaretEdge)
}

/// What a composer text field is to VoiceOver and the UI tests.
struct ComposerFieldAccessibility: Equatable {
    let id: String
    /// Whatever the placeholder says.
    let label: String

    static var composer: ComposerFieldAccessibility {
        ComposerFieldAccessibility(id: "composer-field", label: String(localized: "Message the agent", bundle: .module))
    }
}

extension ComposerAttachmentFlow.Attached {
    /// The caret after the inserted tokens; nil when nothing was inserted (the selection stays).
    var selection: ComposerSelection? { caret.map { ComposerSelection(insertionPoint: $0, in: text) } }
}
