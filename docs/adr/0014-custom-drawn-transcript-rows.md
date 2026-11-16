# 0014. Transcript rows are CoreText layouts built off main, drawn by thin cells

- Status: Accepted; implemented by #729 (until it lands, ADRs 0009 and 0010 describe the code)
- Issue: #729 (spike #731)

## Context

Each transcript row is an `NSHostingController` root (`TranscriptCell`) measured with `sizeThatFits` on the main thread. A switch to an Agent tab builds about a viewport of these roots. On a large transcript (LargeTranscript, 167 rows) the cells alone cost 348 ms of main thread per switch (Debug, M5 Pro, #731), and the whole in-app switch costs ~580 ms in a `-O` build (#724). Release builds and faster Macs don't remove a cost that scales with SwiftUI graphs per row. The same spike drew the same rows from CoreText layouts built off main in plain `NSTableView` cells: 9.7 ms of main thread with layouts cached, 12.5 ms without; laying out all 167 rows in parallel off main took 59 ms. A row's layout costs < 0.1 ms (prompts, collapsed tools, footers) to ~12 ms (a `/context` table reply).

ADR 0009 rejected a CoreText view for accessibility (XCUITest reads `staticTexts`), an own selection and link model, and the highlighter. ADR 0010 rejected TextKit for UI-test visibility, measure cost and link re-plumbing. Both kept SwiftUI `Text`, whose layout can't run off main or be read in cells, which forced fixed-width hanging indents and per-item selection.

## Decision

Every transcript row except pending interactive cards (question/approval) is a precomputed layout: built off main from the row model with CoreText (`CTTypesetter`, AppKit/UIKit-free, shared by macOS and iOS), cached by (row id, version, column width, type settings), per block so a streaming reply re-lays out only its open tail. Cells are thin `NSView`/`UIView` twins that place and draw a finished layout; heights come from the layout (no estimator). Rows lay out in parallel, bottom-up for a pinned open, and draw as they land. Layouts live in one store per agent in `HostScope`, kept and evicted with the warm `AgentSession`, and built while the session is hidden, so a switch to a warm agent does no layout. Code blocks and tables keep horizontal scrolling through a light clip view per block. Message actions and link previews are one shared SwiftUI overlay per table placed from layout rects; menus and cursors are native. Each row exposes its text and links as accessibility elements (VoiceOver and XCUITest). Selection runs within one reply. Pending question/approval cards stay SwiftUI, hosted on demand. Supersedes ADR 0009's SwiftUI `Text` rendering (swift-markdown parsing, block model and cache stand) and ADR 0010.

Rejected:
- One TextKit 2 text view for the whole transcript: cross-message selection for free, but interactive cards become attachment views, streaming edits one large storage, and the viewport still lays out on main.
- `NSTextView`/`UITextView` per row: built-in selection and accessibility, but layout stays on main.
- TextKit 1 off main: works on a confined thread, but it's the older stack and still leaves selection and accessibility to us.
- TextKit 2 off main: not documented as safe off main.
- Keeping SwiftUI cells with a per-window view cache (#466): hides the cost for a few agents, adds memory and re-attach state, leaves cold switches and opens slow.

## Consequences

- We own line breaking, hanging indents (exact, no fixed-width markers), inline-code chips, link hit-testing, selection, accessibility elements and drawing on both platforms. UI tests keep reading transcript text, through our elements.
- Selection within one reply now; transcript-wide selection stays possible over per-row layouts and hit-testing.
- Nothing in a cell measures text on main; a row's height is its layout's height. `RowHeightEstimator`, `TranscriptCell` measurement and the "no layout reads in cells" rule go away with the SwiftUI path.
- Layout memory grows with the warm sessions (8 per host); evicted with them.
- A new row kind needs a layout builder, a cell drawing path, accessibility elements and layout tests; a row with real controls goes in the hosted-card set.
