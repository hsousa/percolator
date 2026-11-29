import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The composer field's storage rules, shared by both twins (AppKit `ComposerNSTextView`, UIKit `ComposerUITextView`,
/// #1075): the storage is display text with one U+FFFC per chip (a `TokenAttachment`); the model text (`[Image #n]`) is
/// rebuilt from it. Works on any attributed string, so the rules are tested without a text view.
@MainActor enum ComposerStorage {
    static let markerUnit: unichar = 0xFFFC

    /// The text in `range` (all by default) with markers lacking a chip dropped, and its chips' tokens in order.
    static func scan(_ storage: NSAttributedString, range: NSRange? = nil) -> (display: String, tokens: [ComposerTokenText.Token]) {
        let whole = range ?? NSRange(location: 0, length: storage.length)
        let string = storage.string as NSString
        var tokens: [ComposerTokenText.Token] = []
        var strays: [Int] = []
        var location = whole.location
        while location < NSMaxRange(whole) {
            let found = string.range(of: "\u{FFFC}", options: .literal, range: NSRange(location: location, length: NSMaxRange(whole) - location))
            guard found.location != NSNotFound else { break }
            if let chip = storage.attribute(.attachment, at: found.location, effectiveRange: nil) as? TokenAttachment {
                tokens.append(chip.token)
            } else {
                strays.append(found.location - whole.location)
            }
            location = NSMaxRange(found)
        }
        let display = NSMutableString(string: string.substring(with: whole))
        for stray in strays.reversed() { display.deleteCharacters(in: NSRange(location: stray, length: 1)) }
        return (display as String, tokens)
    }

    /// The model text of `range` (all by default).
    static func modelText(_ storage: NSAttributedString, range: NSRange? = nil) -> String {
        let scanned = scan(storage, range: range)
        return ComposerTokenText.model(display: scanned.display, tokens: scanned.tokens)
    }

    /// The storage's adapter (stray markers, which never outlive an edit, left out).
    static func adapter(_ storage: NSAttributedString) -> ComposerTokenText {
        let scanned = scan(storage)
        return ComposerTokenText(display: scanned.display, tokens: scanned.tokens)
    }

    /// A display (storage) range as a model selection, clamped; a range ending inside a token covers it.
    static func modelSelection(forDisplay range: NSRange, in storage: NSAttributedString) -> ComposerSelection {
        let text = adapter(storage)
        let length = text.display.utf16.count
        let lower = min(max(0, range.location), length)
        return ComposerSelection(range: text.modelRange(forDisplay: lower..<min(max(lower, NSMaxRange(range)), length)))
    }

    /// A model range as a display (storage) range, clamped to the model text; one ending inside a token covers its chip.
    static func displayRange(forModel range: Range<Int>, in storage: NSAttributedString) -> NSRange {
        let text = adapter(storage)
        let length = text.modelOffset(forDisplayOffset: text.display.utf16.count)
        let lower = min(max(0, range.lowerBound), length)
        let display = text.displayRange(forModel: lower..<min(max(lower, range.upperBound), length))
        return NSRange(location: display.lowerBound, length: display.count)
    }

    /// `text`'s display with `attributes`, each marker carrying a fresh chip from `chip`.
    static func attributed(
        _ text: ComposerTokenText, attributes: [NSAttributedString.Key: Any], chip: (ComposerTokenText.Token) -> TokenAttachment
    ) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text.display, attributes: attributes)
        let string = text.display as NSString
        var next = 0
        for index in 0..<string.length where string.character(at: index) == markerUnit && next < text.tokens.count {
            out.addAttribute(.attachment, value: chip(text.tokens[next]), range: NSRange(location: index, length: 1))
            next += 1
        }
        return out
    }

    /// The smallest replacement turning `storage` into `target` (whose display, attributed, is `targetAttributed`): the
    /// range of the storage that differs and its replacement. Chips outside it are kept (same token, same instance), so
    /// their identity and the undo history around them survive; a surrogate pair is never split. Nil when they're equal.
    static func replacement(
        in storage: NSAttributedString, with target: ComposerTokenText, attributed targetAttributed: NSAttributedString
    ) -> (range: NSRange, replacement: NSAttributedString)? {
        let old = storage.string as NSString
        let new = target.display as NSString
        var newTokens: [Int: ComposerTokenText.Token] = [:]
        var next = 0
        for index in 0..<new.length where new.character(at: index) == markerUnit && next < target.tokens.count {
            newTokens[index] = target.tokens[next]
            next += 1
        }
        func same(_ oldIndex: Int, _ newIndex: Int) -> Bool {
            let unit = old.character(at: oldIndex)
            guard unit == new.character(at: newIndex) else { return false }
            guard unit == markerUnit else { return true }
            let chip = storage.attribute(.attachment, at: oldIndex, effectiveRange: nil) as? TokenAttachment
            return chip != nil && chip?.token == newTokens[newIndex]
        }
        let shorter = min(old.length, new.length)
        var prefix = 0
        while prefix < shorter, same(prefix, prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, same(old.length - 1 - suffix, new.length - 1 - suffix) { suffix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(new.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(new.character(at: new.length - suffix)) { suffix -= 1 }
        let oldRange = NSRange(location: prefix, length: old.length - prefix - suffix)
        let newRange = NSRange(location: prefix, length: new.length - prefix - suffix)
        guard oldRange.length > 0 || newRange.length > 0 else { return nil }
        return (oldRange, targetAttributed.attributedSubstring(from: newRange))
    }

    /// What the storage should read as when it isn't canonical (literal token text not yet a chip, a chip-less marker):
    /// the model text's own adapter; nil when it already is.
    static func canonicalTarget(_ storage: NSAttributedString) -> ComposerTokenText? {
        let scanned = scan(storage)
        let target = ComposerTokenText(model: ComposerTokenText.model(display: scanned.display, tokens: scanned.tokens))
        guard target.display != storage.string || target.tokens != scanned.tokens else { return nil }
        return target
    }

    /// Whether the lines around `range` (storage offsets after an edit) could hold literal token text (`[` and `]`) or a
    /// chip-less marker: when not, what lies outside them was already canonical and a keystroke skips the scan.
    static func mayNeedCanonicalizing(_ range: NSRange, in storage: NSAttributedString) -> Bool {
        let string = storage.string as NSString
        let location = min(max(0, range.location), string.length)
        let line = string.lineRange(for: NSRange(location: location, length: min(range.length, string.length - location)))
        if string.range(of: "[", options: .literal, range: line).location != NSNotFound,
           string.range(of: "]", options: .literal, range: line).location != NSNotFound { return true }
        var next = line.location
        while next < NSMaxRange(line) {
            let found = string.range(of: "\u{FFFC}", options: .literal, range: NSRange(location: next, length: NSMaxRange(line) - next))
            guard found.location != NSNotFound else { return false }
            if !(storage.attribute(.attachment, at: found.location, effectiveRange: nil) is TokenAttachment) { return true }
            next = NSMaxRange(found)
        }
        return false
    }

    /// Whether replacing `ranges` (ascending, disjoint) of `storage` with `strings` adds literal token text (chips' markers
    /// left out); nil when no regex ran (the edited lines can't hold a new token: no `[` and `]` after the edit, or a
    /// malformed edit). Only the edited lines are compared (a token never spans a line break).
    static func makesALiteralToken(_ storage: NSAttributedString, replacing ranges: [NSRange], with strings: [String]) -> Bool? {
        guard ranges.count == strings.count, let first = ranges.first, let last = ranges.last else { return nil }
        let old = storage.string as NSString
        guard first.location != NSNotFound, NSMaxRange(last) <= old.length else { return nil }
        // One past the edit too: deleting a line break joins the next line to the edited one.
        let end = min(NSMaxRange(last) + 1, old.length)
        let line = old.lineRange(for: NSRange(location: first.location, length: end - first.location))
        let before = old.substring(with: line)
        let after = NSMutableString(string: before)
        for (range, string) in zip(ranges, strings).reversed() {
            guard range.location >= line.location else { return nil }
            after.replaceCharacters(in: NSRange(location: range.location - line.location, length: range.length), with: string)
        }
        guard after.range(of: "[", options: .literal).location != NSNotFound,
              after.range(of: "]", options: .literal).location != NSNotFound else { return nil }
        func literalTokens(_ text: String) -> Int {
            ComposerTokenText(model: text.replacingOccurrences(of: "\u{FFFC}", with: "")).tokens.count
        }
        return literalTokens(after as String) > literalTokens(before)
    }

    /// The range an edit lands on in the storage after it: from the first range's start over what replaced them.
    static func editedRange(_ ranges: [NSRange], _ strings: [String]?) -> NSRange? {
        guard let first = ranges.first, let last = ranges.last else { return nil }
        let inserted = strings.map { $0.reduce(0) { $0 + $1.utf16.count } } ?? ranges.reduce(0) { $0 + $1.length }
        let removed = ranges.reduce(0) { $0 + $1.length }
        let length = NSMaxRange(last) - first.location + inserted - removed
        return NSRange(location: first.location, length: max(0, length))
    }

    /// Typed or composed text never carries a bare U+FFFC (the field reserves it for chips).
    static func strippingMarkers(_ text: String) -> String {
        text.contains(ComposerTokenText.marker) ? text.replacingOccurrences(of: "\u{FFFC}", with: "") : text
    }
}
