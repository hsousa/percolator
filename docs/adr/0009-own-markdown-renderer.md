# 0009. Render agent Markdown ourselves on SwiftUI Text

- Status: Superseded by 0014 (Mac transcript, #742); lists and quotes in one Text superseded by 0010. The SwiftUI renderer remains for the iOS transcript until #643 and for preview tabs
- Issue: #376

## Context

The transcript renders assistant Markdown with a third-party SwiftUI package (plus its RichText, Highlightr and SwiftMath dependencies). Its inline code is a tinted, proportional, unpadded run that no public hook can restyle (#362). Our own code already replaces its tables (`MarkdownSegments`, `MarkdownTableView`, for scroll cost, #106), its code blocks (tree-sitter `HighlightedCodeBlock`) and its images (`InlineFileImage`). Transcript text must stay readable by VoiceOver and XCUITest (`staticTexts` scoped to `transcript`), keep links routed through `openURL` (`LinkClickRoute`, link previews, ⌘-click), stay selectable, and build for iOS. Each transcript row is an `NSHostingController` cell in an `NSTableView` (`TranscriptTable`).

## Decision

PercolatorUI renders agent Markdown itself. swift-markdown parses. Consecutive headings, paragraphs, lists and quotes become one SwiftUI `Text`, so a selection runs across them. Fenced code, tables, rules and inline file images are their own views, as today. Inline code is a monospaced run padded with thin spaces and tagged with a `TextAttribute`. A `TextRenderer` draws its rounded chip behind it while drawing the text. Link runs are tagged the same way for the macOS pointing-hand cursor. Parsed blocks are cached by text. The third-party Markdown package and its dependencies are removed.

Rejected:
- A text-engine-based package (custom CoreText view): no accessibility (XCUITest can't read the transcript), own link and selection model, can't use our highlighter.
- Patching or vendoring the current package: we'd own a large copy, and AttributedString backgrounds can't round corners.
- Tint only: a proportional, unpadded run, half of #362.
- A hand-written block parser: swift-markdown is already a dependency and covers GFM.

## Consequences

- We own streaming behaviour: closing half-written spans and fences while a reply streams, and keeping per-update cost bounded on long replies.
- Inside transcript cells, nothing may read text layout through preferences, `GeometryReader` or `Text.LayoutKey` during layout. Decorations are drawn in the `TextRenderer`. Hover data is written to a non-observed box at draw time.
- Markdown coverage is what swift-markdown parses plus what we map. A new element (math, footnotes, HTML) needs explicit support, or it shows as plain text.
- Selection runs within one prose `Text` and stops at code blocks, tables and images.
- iOS shares the renderer; the cursor code is macOS-only.
