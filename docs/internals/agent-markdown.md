# Agent Markdown renderer (`packages/PercolatorUI/Sources/PercolatorUI/Agent/Markdown/`)

ADR 0009. Finished assistant text: `MarkdownBlock` -> `AgentMarkdownView` (streaming stays on the third-party reader until #553).

## Pipeline
- `AgentMarkdownView` (Equatable on text + row): with a `fileRow`, `TranscriptFileLinks.rewritten(text)` first, image scheme `percolator-file`; then `MarkdownBlockCache.shared.blocks(text, imageScheme:)`.
- `MarkdownBlockCache`: NSCache, key `"<scheme>|<text>"`, count 2000, cost = UTF-8 bytes x 8, cap 64 MB. Thread-safe so #556 can fill it off main.
- `AgentMarkdown.parse`: swift-markdown `Document` -> `[AgentMarkdownBlock]`. `Builder` appends headings, paragraphs, lists, quotes and HTML blocks into one `prose` `AttributedString` until a code block, table, thematic break or file image flushes it.
  - Between blocks: `"\n"` plus a gap line in `AgentMarkdown.gapFont` (6 pt). Between list items: `"\n"` only. A depth-0 list's first item gets the gap.
  - Lists: marker runs `.secondary`; bullets `•`/`◦` alternate by depth, 4 spaces per depth; ordered = `start + index`; tasks `☑︎`/`☐`. An item's first paragraph shares the marker line; later children recurse at depth + 1 (no hanging indent: #555).
  - Quotes: `▍ ` bar (secondary 50%) at the start of every line of the block, body `.secondary` except link runs.
  - File images: every `percolator-file:` image in a paragraph is its own `.image` block; the text around it stays prose, trimmed of whitespace (thin spaces kept).
  - Unknown containers recurse into their children; unknown leaves are dropped or shown as raw text.
- Inline (`appendInline`, shared with table cells): emphasis/strong/strikethrough = `inlinePresentationIntent`, links = `.link`, soft break = space, hard break = `"\n"`, image within text = alt text. Code spans: prose `.chip` = `U+2009` + code + `U+2009`, tagged `InlineCodeKey`; table cells `.intent` = `.code` intent (`MarkdownTableView.styled`: monospaced, primary, primary 8% background).

## Drawing (`ProseText.swift`)
- `AgentMarkdown.parts(of:)` splits a prose run by (`InlineCodeKey`, `HeadingKey`, link). `text(_:)` makes one `Text` per part (code: `.monospaced()`, `.primary`, `InlineCodeChip`; link: `LinkRun`; heading 1 `.title2`, 2 `.title3`, else `.headline`, semibold) and joins them by `LocalizedStringKey` interpolation.
- One interpolation holds at most `maxInterpolatedTexts` (64) parts: a `Text` of a few hundred interpolated parts lays out as one empty line (a 100-item list measured 14 pt). `joined` nests chunks; custom attributes survive nesting.
- `ProseRenderer` (`TextRenderer`): per line, `ChipRects.merge` unions consecutive chip runs (the thin-space padding falls back to another font, so one span is several runs), pads 1 pt vertically, fills radius 4 at primary 8%, then draws the glyphs. It records link run bounds in `LinkRectBox` (Mutex, not observed: a draw invalidates nothing).
- `ProseText`: `.lineSpacing(AgentMarkdown.lineSpacing)` (3), `.fixedSize(horizontal: false, vertical: true)`; macOS `onContinuousHover` -> `LinkHover` (pointing hand over a link, I-beam once off it, arrow on exit).
- Nothing reads layout during layout: no preferences, `GeometryReader` or `Text.LayoutKey` in cells.

## Height estimate
`RowHeightEstimator.markdown` mirrors the builder without parsing (open cost, #456): prose lines `markdownLineHeight` (16 + line spacing), source lines of a paragraph joined (soft breaks) unless a hard break, list item or heading starts a line; a gap per block, also before a heading, after it and before a list's first item, never between list items (loose lists included). Prose must not be estimated taller than it renders (`AgentMarkdownHeightTests`): a row measured shorter than its estimate near the bottom pulls Jump to latest back up (`TranscriptTableBehaviourTests.newOutputDuringJumpToLatestDoesNotJitter`). Code blocks: #558.
