import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Markdown drawn while typing (#129), for both composer fields (#1075): attributes only (font, colour, strikethrough,
/// list/quote paragraph indents) from `ComposerMarkdownStyle`, set straight on the storage, so the characters, the model
/// text, copy and send stay exactly what was typed and no undo step is added. Stretches already drawn right are left alone.
@MainActor enum ComposerMarkdownRestyle {
    /// A list item's first line starts this far in; a wrapped line hangs under its text.
    static let listInset: CGFloat = 4
    /// Each `>` level indents a quote line this far.
    static let quoteInset: CGFloat = 10

    /// Restyles `storage` (display text) in `body`; true when an attribute changed.
    @discardableResult static func apply(to storage: NSTextStorage, body: PlatformFont) -> Bool {
        let length = storage.length
        guard length > 0 else { return false }
        let scan = ComposerMarkdownStyle.scan(storage.string)
        var pieces: [(range: NSRange, style: ComposerMarkdownStyle.Style)] = []
        var cursor = 0
        for run in scan.runs {
            if run.range.lowerBound > cursor { pieces.append((NSRange(location: cursor, length: run.range.lowerBound - cursor), [])) }
            pieces.append((NSRange(location: run.range.lowerBound, length: run.range.count), run.style))
            cursor = run.range.upperBound
        }
        if cursor < length { pieces.append((NSRange(location: cursor, length: length - cursor), [])) }
        var looks: [UInt8: Look] = [:]
        var changed = false
        for piece in pieces {
            let look = looks[piece.style.rawValue] ?? Look(piece.style, body: body)
            looks[piece.style.rawValue] = look
            guard !look.covers(piece.range, in: storage) else { continue }
            if !changed { storage.beginEditing() }
            changed = true
            storage.addAttribute(.font, value: look.font, range: piece.range)
            storage.addAttribute(.foregroundColor, value: look.colour, range: piece.range)
            if look.strike {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: piece.range)
            } else {
                storage.removeAttribute(.strikethroughStyle, range: piece.range)
            }
        }
        var paragraphEnd = 0
        for paragraph in scan.paragraphs {
            changed = clearParagraphStyle(paragraphEnd..<paragraph.range.lowerBound, in: storage, editing: changed)
            let range = NSRange(location: paragraph.range.lowerBound, length: paragraph.range.count)
            let style = paragraphStyle(paragraph, in: storage, body: body)
            var effective = NSRange()
            let current = storage.attribute(.paragraphStyle, at: range.location, longestEffectiveRange: &effective, in: range) as? NSParagraphStyle
            if effective != range || current != style {
                if !changed { storage.beginEditing() }
                changed = true
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }
            paragraphEnd = paragraph.range.upperBound
        }
        changed = clearParagraphStyle(paragraphEnd..<length, in: storage, editing: changed)
        guard changed else { return false }
        storage.endEditing()
        return true
    }

    /// A quote's lines start `quoteInset` in per level, a list item's `listInset` further; wrapped lines hang where the
    /// text starts (after the `>` prefix, indent and marker as drawn).
    private static func paragraphStyle(
        _ paragraph: ComposerMarkdownStyle.Paragraph, in storage: NSTextStorage, body: PlatformFont
    ) -> NSParagraphStyle {
        let prefix = (storage.string as NSString).substring(with: NSRange(location: paragraph.range.lowerBound,
                                                                         length: paragraph.contentStart - paragraph.range.lowerBound))
        let width = (prefix as NSString).size(withAttributes: [.font: body]).width
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = CGFloat(paragraph.quoteDepth) * quoteInset + (paragraph.listItem ? listInset : 0)
        style.headIndent = style.firstLineHeadIndent + width
        return style
    }

    /// Takes an indenting paragraph style off `range` (a line that is no longer a quote or item; typed text may carry
    /// the system's default style, left alone); returns whether editing is open.
    private static func clearParagraphStyle(_ range: Range<Int>, in storage: NSTextStorage, editing: Bool) -> Bool {
        guard !range.isEmpty else { return editing }
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        var indented = false
        storage.enumerateAttribute(.paragraphStyle, in: nsRange) { value, _, stop in
            guard let style = value as? NSParagraphStyle, style.firstLineHeadIndent != 0 || style.headIndent != 0 else { return }
            indented = true
            stop.pointee = true
        }
        guard indented else { return editing }
        if !editing { storage.beginEditing() }
        storage.removeAttribute(.paragraphStyle, range: nsRange)
        return true
    }
}

/// The attributes one style draws with.
@MainActor private struct Look {
    let font: PlatformFont
    let colour: PlatformColor
    let strike: Bool

    init(_ style: ComposerMarkdownStyle.Style, body: PlatformFont) {
        let bold = !style.isDisjoint(with: [.strong, .heading])
        let italic = style.contains(.emphasis)
        if style.contains(.code) {
            font = .monospacedSystemFont(ofSize: body.pointSize, weight: bold ? .bold : .regular)
        } else {
            #if os(macOS)
            var traits: NSFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.bold) }
            if italic { traits.insert(.italic) }
            font = traits.isEmpty ? body : NSFont(descriptor: body.fontDescriptor.withSymbolicTraits(traits), size: body.pointSize) ?? body
            #else
            var traits: UIFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.traitBold) }
            if italic { traits.insert(.traitItalic) }
            font = traits.isEmpty ? body : body.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: body.pointSize) } ?? body
            #endif
        }
        #if os(macOS)
        colour = style.isDisjoint(with: [.syntax, .listMarker, .quote]) ? .labelColor : .secondaryLabelColor
        #else
        colour = style.isDisjoint(with: [.syntax, .listMarker, .quote]) ? .label : .secondaryLabel
        #endif
        strike = style.contains(.strike)
    }

    /// Whether `range` already draws with these attributes throughout.
    func covers(_ range: NSRange, in storage: NSTextStorage) -> Bool {
        func uniform(_ key: NSAttributedString.Key, _ matches: (Any?) -> Bool) -> Bool {
            var effective = NSRange()
            let value = storage.attribute(key, at: range.location, longestEffectiveRange: &effective, in: range)
            return effective == range && matches(value)
        }
        return uniform(.font) { ($0 as? PlatformFont) == font }
            && uniform(.foregroundColor) { ($0 as? PlatformColor) == colour }
            && uniform(.strikethroughStyle) { strike ? ($0 as? Int) == NSUnderlineStyle.single.rawValue : $0 == nil }
    }
}
