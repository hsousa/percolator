# 0075. The Mac sidebar is our own table with drawn session rows

- Status: Accepted
- Issue: #1715

## Context

The Mac sidebar was a SwiftUI `List`. Scrolling it was choppy with many sessions working while the Mac was busy, where other apps stayed smooth.

- After #1652 a quiet Mac spent 6.7–8.7 ms of main thread per scrolled frame, almost all of it SwiftUI building each row as the `List` reused its cells. Plain `Text` rows in the same `List` cost 3.4 ms (`docs/internals/perf.md`, Sidebar scroll). A frame at 120 Hz has 8.3 ms.
- A working session sends up to about 13 upserts a second. The row read its session from the store, so each one re-ran the row's body, and each working row held two `TimelineView`s ticking once a second for a tooltip and a label nobody was reading.
- Measured with 10 of 126 sessions working (`perf.md`, Sidebar scroll): the `List` scrolled at 21–23 frames/s, 43–46 ms of main thread a frame, and at 25–27 with every core busy. With none working it held 110–117. The updates of working sessions, not the scroll alone, were what dropped the frames.
- The spinner is a Core Animation rotation and costs the main thread nothing.
- Session rows are nearly all the rows, and the only ones that change while agents work. A project or group header changes when the person acts.
- 62 UI test files find sidebar elements by accessibility id.

## Decision

One space's rows are an `NSTableView` of our own (`SidebarTable`), a table row per `SidebarListRow`, in the List's place inside the spaces pager. A session row is one AppKit view that draws itself (`SidebarSessionRowNSView`): tree lines, glyph, title, the trailing count and controls, from a pure layout (`SidebarSessionRowLayout`) and the same pure style types the SwiftUI row uses. Its tooltip and accessibility label are computed when asked, never on a timer. Its accessibility elements are the ones the SwiftUI row had, with the same ids. Only a pending approval's tool and Allow / Deny are hosted SwiftUI inside the row, as the transcript hosts its pending question (ADR 0014).

Project and group headers stay the SwiftUI views they were, each in a hosting view kept per row (never reused for another row), so they keep the tile, hover controls, menus and the project editor's popover unchanged.

What a session row shows beyond its `SidebarModel.Row` (its session, queue slot, landing, typing title) is read per row under its own observation, outside any SwiftUI update: a session's change redraws that row alone.

A session row is the table's drag source and writes the payload SwiftUI's `.draggable` wrote; headers keep `.draggable`. The drop stays one SwiftUI `dropDestination` on the whole table, with the rows' frames read from the table when asked. iOS keeps its SwiftUI rows.

Rejected:

- Cutting the churn only (rows not reading the session, no timers): would have removed most of the drop, but leaves a scroll at 7–8 ms a frame against 8.3 available, with nothing to spare on a busy Mac. The person chose the table.
- A hosting view per session row, kept and never reused: no SwiftUI on scroll, but each upsert still runs a SwiftUI update per row, and a hundred live hosting views cost memory and layout.
- Drawing the headers too: the project tile, its hover controls and popover are the larger part of the sidebar's SwiftUI and are a tenth of its rows; left for when a measurement asks for it.
- Layer-per-part rows (CALayers for text and glyph): more objects per row than one drawn layer, for content that redraws only when it changes.

## Consequences

- A scroll builds no SwiftUI for session rows, and an upsert touches one row's drawing at most: 116–120 frames/s at about 4.5 ms a frame with 10 sessions working, with or without every core busy.
- The session row exists twice: `SidebarSessionRowView` (iOS, drag preview) and `SidebarSessionRowNSView` (Mac). They share `SidebarRowContent`, `SidebarRowStyle`, `StatusGlyphStyle`, `SidebarRowText` and `SidebarMetrics`; a change to the row's look or wording goes in those, and a new part needs both views and `SidebarSessionRowLayout`.
- The Mac row's accessibility is hand-built: a new control in a session row needs its element, id and press.
- Nothing a session row reads may be read inside `SidebarTable`'s SwiftUI update, or every upsert re-runs it.
- Selection, row animations, the context menu, the selected row's fill and the reveal on a footer change are the table's, not SwiftUI's.
- The sidebar's rules about `List` rows (no `.reorderable`, plain `.draggable`, no row drop destination, `NativeSelectionSuppressor`) no longer apply to session rows; headers are plain SwiftUI in a hosting view.
