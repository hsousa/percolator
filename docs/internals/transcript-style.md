# Transcript style

One style source for transcript rows (epic #1025, #1438): `TranscriptStyle` in
`packages/PercolatorUI/Sources/PercolatorUI/Agent/TranscriptStyle.swift`. A row picks an **archetype**, never a number.
Prose (Markdown replies) and the prompt bubble keep their own shape (`TranscriptType`, `PromptBubbleMetrics`).

## Base tokens

`BaseTokens` (`Tokens.swift`) holds only what the transcript and panels both draw with, so the two never drift:

| Token | Value | Read by |
|---|---|---|
| `markSlot` | 20 pt | `TranscriptStyle.line.markSlot`, `PanelGeometry.mac.iconSlot` |
| `cardCornerRadius` | 12 pt | transcript cards, request cards, content blocks, `PanelGeometry` cards (Mac was 8) |
| `hairlineOpacity` | 10 % label colour | card, request-card and content-block outlines |
| `bandOpacity` | 4 % label colour | card header band (every card, request cards included) |
| `tintedFillOpacity` | 14 % status colour | "Needs you" pill |

Status colours are the `status*` colours in `Tokens.swift` (`statusWaiting`, `statusWaitingText`, `statusError`,
`statusSuccess`, `statusMerged`); `PanelTint.Role` names the same system colours. Panel tiles keep their own radius
(10 Mac, 12 touch); a panel's touch icon slot stays 28.

## Shape

`TranscriptStyle` is a `Hashable`, `Sendable` struct with two values:

- `.mac`: designed at 15 pt prose. Request-card buttons take their own size.
- `.touch` (iPhone, iPad): designed at 17 pt (`.body` at the default text size). Request-card buttons at least 44 pt.

Both are the same geometry; only the glyph's design size (15 / 17, the platform's body size) and the hit target differ.
`.current` is the platform's.

`scaled(bodySize:)` multiplies sizes and insets (mark slot, glyph, gaps, paddings) by `bodySize / designBodySize`.
Radii, opacities and hit targets never scale: radii are base tokens panels share, a hit target is a finger.

### Where rows read it

- Drawn rows (ADR 0014): `TranscriptLayoutContext.style` holds the unscaled style (`.current` by default), so it is part
  of every layout's cache key (`TranscriptLayoutStore` slot, `TranscriptPieceCache.Key`); layouts read
  `context.rowStyle` (scaled to the context's body size). A different style lays rows out again.
- SwiftUI rows: `\.transcriptStyle`, set scaled to `@ScaledMetric(relativeTo: .body)` by `transcriptStyleEnvironment()`
  on `AgentSurfaceView` and on the Mac pending-question hosting root.

## Prompt bubble

- Shape: `PromptBubbleMetrics`. States: sent, sending (dimmed), queued, paused, delivered (dimmed + caption), read mid-turn.
- Formatted (#1712): the Markdown the composer styled, inline code as the replies' chip, fenced code in a content block without its header, known commands in the accent colour; key `prompt.formatted`.
- Notes card (#1645, ADR 0069): a message with `UserMessage.notes` / `QueuedPrompt.notes` shows the pure `PromptNotesCard` in the
  bubble, never its prompt text. Drawn by `PromptNotesLayout`, SwiftUI twin `PromptNotesCardView`. Anatomy: message (prose, clamped
  like a prompt), then per run of notes on one page its address (metadata, secondary, one line, plain text: the page chose it) over
  the notes. A note is a Line: its number as the mark, the person's words, under them the element's name and its screenshot's `#n`.
- Show details / Hide details at the foot opens every note's selector, HTML and styles (caption mono) under it. Hugs what shows
  closed, at least `card.minWidth` when it has details. All states of the bubble apply, dimmed as one.
- An unknown target kind shows its words alone; with no details there is no toggle. Another source of notes (#1157) fills
  `PromptNotesCard`'s sections and details, never a second card.
- Keys `prompt.notes`, `prompt.notes.queued`, `prompt.notes.unknown`.

## Archetypes

### Line

A one-line row: tool line, activity mark, task row, compact notice.

- Anatomy: mark slot (`line.markSlot`, 20) | gap (`line.gap`, 8) | text. The glyph (`line.glyphSize`: 15 Mac, 17
  iPhone) centres in the slot; a spinner draws at glyph size.
- States: idle, running (spinner), done, failed (`statusError` glyph), waiting (`statusWaiting` glyph).
- One slot for every line, task row and activity mark, so marks line up down the transcript and inside cards.
- Built by `LineGeometry` (drawn: `mark`, `glyphRect`, `textX`, `textTop`) and its SwiftUI twin `LineStack` + `RowIcon` /
  `LineGlyph`. Lines: tool, tool group (its live entry and job lines hang at `textX`), subagent header, activity (the
  bubbles are the glyph square), thinking (its bar under the slot's middle), notice, exit, turn footer mark.
- Messages into the turn (#1512): the prompt bubble. States: delivered (dimmed as a queued one, caption "Delivered", its actions on hover; `prompt.queued.delivered`), read (a plain bubble inside its turn; `prompt.midTurn`).
  Quick reply = prose in the secondary colour under a small "Quick reply" caption, never a card (`prose.quickReply`).
- Turn fold (#1508): a line. States: finished (`clock` mark, "Worked for …"), running (`clock`, "Working" + the turn's time ticking after it, `ElapsedSlot` from the prompt's send),
  with failures (trailing "N failed" + triangle in `statusError`), open and closed (its chevron), woken (`bell` mark, the same words and ticking time, #1668; the tooltip says a background task started it; a reply alone has no line), nothing to open (all its work in view: no chevron, its place kept), partial (its first rows not loaded, #1610: "180+ steps", no edits or failures). Words secondary;
  trailing steps, `+N −M`, failures; hover = started/finished time and cost; gap = `TranscriptGap.message` to whatever is next to it. Opening/closing plays `TranscriptFoldSlide`. Keys `line.turnFold`, `.live`, `.failed`, `.woken`, `.partial`.

### Card

Outlined: task, compaction, subagent, merge queue cards.

- Anatomy: frame (no fill, `card.hairlineOpacity` outline, `card.cornerRadius` 12); header band
  (`card.bandOpacity`) when the card has a header; rows inset by `card.padding`, each a Line (same slot, glyph, gap), so
  a card row's text starts at padding + slot + gap.
- Built by `CardFrame` (drawn: `backdrops(box:band:)`, `bandHeight`, `hugging`, `textX`) and its SwiftUI twin
  `TranscriptCard` (+ `TranscriptCardHuggingWidth`). The band is a backdrop clipped to the frame (`Backdrop.clip`): the
  card's top corners, all four when the card is collapsed. A collapsible card's fold starts under the band, so collapsed
  it is the band alone; the toggle is the band.
- Width: a card that hugs its rows (task, compaction) is `card.minWidth` (280) to `card.maxWidth` (520), never past the
  column; a card holding transcript rows (subagent) takes the column. Widths never scale.
- Cards: task (`TodoCardLayout`; header "n of m tasks done" on the band, one line per task, the running task's spinner
  at glyph size), compaction (`StatusRowLayout.compacting` / `TurnActivityRow`; no header: one line, the bar and the
  detail hanging at its text), subagent (`ToolLayout.subagent` / `SubagentBlock`; the column wide, header line on the
  band, Open in Tasks at the header's text, nested rows inset by the padding).
- Merge queue card (`LandingCardLayout` over the pure `LandingCard`, twin `LandingCardView`; `card.landing.landed`, `.returned`, `.after`):
  always open, hugs its lines; mark, title and commit on the band; Details is the cell's native button (`.landingDetails`), on
  touch the card's width and `requestCard.minHitTarget` tall. Archive Session (`landing-archive`, #1632) trails it on
  the latest landing's card only (`TranscriptHostCore.archivableLanding`; none once work came back), drawn cells only, prominent but after a
  failed After Landing command, never with a key equivalent. No steps: no buttons. A state it doesn't know: the notice's line.
- States: collapsed, expanded, live (rows updating), finished; the task card also all done (collapsed by default).

### Request card

A card that needs the person: tool approvals, questions, spawn plans, projects an agent asks for, the merge queue's approval (SwiftUI, hosted; ADR 0014).

- Anatomy: a Card frame (`requestCard.card`: hairline, radius; no tint, the body is the surface's `.background` so
  the current question tab, filled with it, opens into the card); always a header on the plain card band (`card.bandOpacity`). A waiting approval adds a "Needs you" pill
  (`NeedsYouPill`: `requestCard.tint` = `.attention` = `statusWaiting` at `tintOpacity`,
  `pillHorizontalPadding`/`pillVerticalPadding`, label `statusWaitingText`, id `request-needs-you`) before the eyebrow;
  a question has no pill (obviously waiting). Every section (header, rows, footer) inset by `card.padding`; option-row hover and the
  secondary button fill are the label colour at `hoverOpacity` / `buttonFillOpacity`.
- Pieces: `PendingCard`, `PendingCardHeader(needsYou:)`, `PendingCardHairline`, `PendingCardFooter`,
  `PendingCardButtonStyle` (`PendingCardChrome.swift`); cards `PendingApprovalCard` (approval, spawn, merge queue, held),
  `ProjectRequestCard` and `QuestionBlock`.
- Buttons: a hit area at least `requestCard.minHitTarget` square (touch 44; the pill keeps its size).
- Controls: footer buttons and question tabs round at `controlCornerRadius` (8), a button pressed / disabled at
  `pressedOpacity` / `disabledOpacity`; key caps `keyCapCornerRadius` (5) on the label colour at `keyCapFillOpacity`
  (on a prominent button white at `onAccentFillOpacity`, outlined at `onAccentBorderOpacity`); choice marks fill the
  line slot (`line.markSlot`, `line.gap` before the label), a check box at `checkboxCornerRadius` (6), unselected
  outlines (and a tab's number) at `controlBorderOpacity`; the Recommended pill the accent at `accentFillOpacity`; a
  sent preview box `previewCornerRadius` (6) on the quaternary label at `previewFillOpacity` (drawn `.quaternaryHalf`).
- `ProjectRequestCard` (#1732): waiting, being added (no pill, fields disabled, the footer is a spinner or ring with how far it is, plus Cancel
  while a clone runs), failed (waiting again, the reason over the footnote), gone once the project is there or it was denied: no record.
- States: waiting, answering (buttons disabled), answered: an approval leaves a decision mark on the tool line; a
  question leaves its record (`QuestionRecordBlock` / drawn `CardRowLayout.record`), a plain Card (status line on the
  band) whose expanded read-only question cards are plain cards too (plain band, no pill). Its status symbol and
  option marks are line marks (`line` glyph, slot, gap); options not chosen dim to `dimmedOpacity`.
- Notices above the composer (limit, model problem, start error, provider) are no transcript card: `NoticeStack`'s region surface (`ui.md` Notices).

### Content block

Code, diff, table, raw output.

- Anatomy: `contentBlock.cornerRadius` 12, `contentBlock.hairlineOpacity` outline, the code fill (`SyntaxPalette.fill`).
  Inline code chips are prose, not blocks.
- Built by `ContentBlockFrame` (drawn: `fill`/`border` piece decorations, first and last, for code blocks and tables;
  `backdrops(_:clipsPieces:)` for tool bodies) and its SwiftUI twin `transcriptContentBlock()` (`HighlightedCodeBlock`,
  `MarkdownTableView`, `InlineDiffView`, `RawJSONTile`, `ToolBody`'s output).
- Blocks: code block, table (hugs its grid; the row wide when it scrolls), diff (header strip and lines clipped to it),
  tool output and raw JSON (text `RawJSONTileMetrics.padding` in, clamped at its cap: the frame follows the clamp, Show
  more / Show less inside it; "Output truncated" under it), Unrecognized output, generated-image placeholder
  (`ToolBodyMetrics.maxContentHeight` square).
- Turn gallery (#1522, `TurnGalleryLayout`, sizes `TurnGalleryMetrics`): the images a turn generated, under its reply and
  outside its fold. One: the picture alone under the hairline. Several: the selected one, at the text's edge, in a frame of fixed
  height (as wide as the widest picture, so the strip stays put) and a strip of block cells, beside it from
  `sideStripWidth`, else under it. The selected cell is ringed in the accent. No scrolling (a nested vertical scroller
  can't take the wheel): the strip shows a window around the selected, an end cell with more behind it reads "+N".
  States: single, several, generating (the placeholder; a cell's `photo` glyph). Keys `content.gallery`, `.single`,
  `.generating`. In an opened fold the calls are plain lines (`ToolRow.isInGallery`).
- States: folded, unfolded, scrolled (nested scroller), streaming.
- Diff vocabulary = `DiffMarks` (#1448), shared with the diff tab (`DiffFileView`, bars, cards, navigator) and the
  workspace Diff row: a line's mark (`+`, `−` U+2212, space) and wash (`washOpacity` over `diffAdded`/`diffRemoved`),
  and the `+N`/`−M` count text (optionally capped). Neither side spells a mark, wash or count itself. The diff tab's own
  values (hunk band, word emphasis, reason chip, image tile, card frames) are allow-list entries in
  `TranscriptStyleLiteralGuardTests`, which scans `Agent/`, `Diff/` and `Files/`.

## A new row needs

1. An archetype (or prose / prompt bubble); no new numbers. A value both transcript and panels need goes in
   `BaseTokens`; one only the transcript needs goes in `TranscriptStyle`, with a test.
2. Its states listed above.
3. Its events in Protocol `TranscriptGallerySamples`, its key in `TranscriptGallery.coverage` and a branch in
   `TranscriptGallery.keys(of:)` (see Gallery).

## Gallery

`TranscriptGallery` (PercolatorUI, #1439) is every archetype and prose/prompt in every state, with a coverage key per
state (`line.tool.failed`, `card.todos.live`, `request.spawn`, `content.diff`, …).

- Fixtures: each `TranscriptGallerySamples` sample (Protocol; the same events the demo home's "transcript gallery"
  project shows, Core `DemoTranscriptSeed`) folded and built as the agent surface builds rows (grouped, live row, task
  card, pending cards). What isn't an agent event (a prompt being sent, a paused queue, decision marks, slot jobs, spawn
  plans, turn folds) is added on top as `client: …`/`waiting: …` entries.
- `keys(of:)` reads each key from the row's state; it is an exhaustive switch, so a new `TranscriptRow` case doesn't
  compile until it has keys. Expanded/collapsed and folded/unfolded are no keys: every layout holds both states.
- `TranscriptGalleryTests`: the fixtures draw exactly `coverage`; every row case appears. `TranscriptGalleryRenderTests`
  (Mac): every drawn row lays out and paints through `TranscriptDrawnCell`, every request card hosts
  `PendingQuestionRow`, at Mac (`.mac`, 760) and iPhone (`.touch`, 390) column width, light and dark. No image snapshots.
