# 0010. Lists and quotes are rows, each its own Text

- Status: Superseded by 0014 (Mac transcript, #742); still the rule of the SwiftUI renderer (iOS transcript until #643, preview tabs)
- Issue: #555

## Context

ADR 0009 joins consecutive headings, paragraphs, lists and quotes into one SwiftUI `Text`, so a selection runs across them. A list item or quote line that wraps then starts its next line at the left edge, not under its text. SwiftUI `Text` ignores `NSParagraphStyle` (`headIndent` included: checked on macOS 27, every wrapped line starts at x 0), a `TextRenderer` can move lines but not reflow them (selection and link hit-testing stay at the laid-out positions), and cells may not read text layout (ADR 0009). The message Copy action copies a whole reply as Markdown.

## Decision

A prose block is a list of rows (`ProseRow`), each drawn as one `Text`. Consecutive headings, paragraphs and HTML at the same indent and quote stay one row, so a selection still runs across them. Each list item's first paragraph is a row beside its marker; an item's later paragraphs and nested blocks are rows under its text. A row's leading inset, marker column and quote bar position are fixed widths computed at parse time, so wrapped lines start under the text with no layout reads. This replaces ADR 0009's "lists and quotes join the one prose `Text`"; everything else in 0009 stands.

Rejected:
- TextKit prose view (`NSTextView`/`UITextView`): paragraph styles and cross-block selection, but reverses 0009's core choice. UI tests stop seeing `staticTexts`, it costs more to measure and scroll, and links, previews and menus need re-plumbing on both platforms.
- Shifting wrapped lines in the `TextRenderer`: no reflow, so selection and link hits drift from the drawn glyphs.
- Measuring markers or lines to place them: a layout read in cells (0009).

## Consequences

- A selection stops at each list item, item paragraph and quote row. Copying a whole reply goes through the message Copy action (design follow-up #565).
- Marker columns are fixed widths (bullet, checkbox, widest ordered number × a digit width), never measured.
- Space between rows mirrors the old in-`Text` separators (block gap, line spacing between items), so `RowHeightEstimator.markdown` stays no taller than the render.
