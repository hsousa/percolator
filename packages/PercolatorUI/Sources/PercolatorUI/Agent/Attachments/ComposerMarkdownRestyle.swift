import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Markdown drawn while typing (#129), for both composer fields (#1075): attributes only (font, colour, strikethrough,
/// a mark on inline code that `ComposerTextFragment` draws a chip behind, list/quote paragraph indents) from `ComposerMarkdownStyle`, set straight on the storage, so the characters, the model
/// text, copy and send stay exactly what was typed and no undo step is added. Stretches already drawn right are left alone.
@MainActor enum ComposerMarkdownRestyle {
    /// A list item's first line starts this far in; a wrapped line hangs under its text.
    static let listInset: CGFloat = 4
    /// Each `>` level indents a quote line this far.
    nonisolated static let quoteInset: CGFloat = 10

    /// Restyles `storage` (display text) in `body`, the `/commands` in `commands` tinted (#1712); true when an attribute
    /// changed.
    @discardableResult static func apply(to storage: NSTextStorage, body: PlatformFont, commands: KnownCommands = KnownCommands()) -> Bool {
        let length = storage.length
        guard length > 0 else { return false }
        let scan = ComposerMarkdownStyle.scan(storage.string)
        let pieces = pieces(scan, length: length, commands: CommandMention.all(in: storage.string, outside: scan.code)
            .filter { commands.contains($0.mark) }.map(\.range))
        var looks: [Kind: Look] = [:]
        var changed = false
        for piece in pieces {
            let look = looks[piece.kind] ?? Look(piece.kind, body: body)
            looks[piece.kind] = look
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
            if look.chip {
                storage.addAttribute(.composerCodeSpan, value: true, range: piece.range)
            } else {
                storage.removeAttribute(.composerCodeSpan, range: piece.range)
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

    /// What a stretch draws as.
    fileprivate struct Kind: Hashable {
        var style: ComposerMarkdownStyle.Style = []
        var isCodeSpan = false
        var isCommand = false
    }

    /// The whole text in stretches of one kind: the scan's runs and what lies between them, cut at the commands.
    private static func pieces(_ scan: ComposerMarkdownStyle.Scan, length: Int, commands: [Range<Int>]) -> [(range: NSRange, kind: Kind)] {
        var pieces: [(range: NSRange, kind: Kind)] = []
        var commands = commands[...], codeSpans = scan.codeSpans[...]
        func add(_ range: Range<Int>, _ style: ComposerMarkdownStyle.Style) {
            while let span = codeSpans.first, span.upperBound <= range.lowerBound { codeSpans.removeFirst() }
            let isCodeSpan = style.contains(.code) && codeSpans.first?.contains(range.lowerBound) == true
            var start = range.lowerBound
            while start < range.upperBound {
                while let command = commands.first, command.upperBound <= start { commands.removeFirst() }
                let isCommand = commands.first?.contains(start) == true
                let end = min(range.upperBound, commands.first.map { isCommand ? $0.upperBound : $0.lowerBound } ?? range.upperBound)
                pieces.append((NSRange(location: start, length: end - start), Kind(style: style, isCodeSpan: isCodeSpan, isCommand: isCommand)))
                start = end
            }
        }
        var cursor = 0
        for run in scan.runs {
            add(cursor..<run.range.lowerBound, [])
            add(run.range, run.style)
            cursor = run.range.upperBound
        }
        add(cursor..<length, [])
        return pieces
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

extension NSAttributedString.Key {
    /// An inline code span in the composer's field, backticks included (`ComposerTextFragment` draws its chip).
    static let composerCodeSpan = NSAttributedString.Key("percolator.composer.code")
}

/// The attributes one kind of stretch draws with.
@MainActor private struct Look {
    let font: PlatformFont
    let colour: PlatformColor
    let strike: Bool
    let chip: Bool

    init(_ kind: ComposerMarkdownRestyle.Kind, body: PlatformFont) {
        let style = kind.style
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
        let isDimmed = !style.isDisjoint(with: [.syntax, .listMarker, .quote])
        #if os(macOS)
        colour = kind.isCommand ? .controlAccentColor : isDimmed ? .secondaryLabelColor : .labelColor
        #else
        colour = kind.isCommand ? .tintColor : isDimmed ? .secondaryLabel : .label
        #endif
        chip = kind.isCodeSpan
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
            && uniform(.composerCodeSpan) { ($0 != nil) == chip }
    }
}
