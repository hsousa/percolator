# Link destinations (UI side) internals

How terminal and transcript links show where they go before they open (#535, ADR 0007). Read on demand; rules for every change: `packages/PercolatorUI/AGENTS.md` LinkPreview. Update in the same change that alters the behavior.

## `LinkDestination`

- Printable ASCII only. `URL.absoluteString` already gives the host as punycode (`аpple.com` -> `xn--pple-43d.com`, a fraction slash folds into the label) and percent-encodes path/query; `escaped` encodes anything left (controls, space, DEL, non-ASCII). `LinkAskPrompt.destination` uses the same `escaped`.
- Up to `maxLength` (300) the full URL shows. Longer, with an authority: scheme (max 32) + `://`, userinfo -> `…@`, host (Foundation-decoded so IDN stays punycode, then every delimiter `/?#@%:[]\` re-escaped so a `%2F`/`%40` can't fake the host's end; IPv6 in brackets; over 120 keeps its end), port, then path+query+fragment losing their middle. Without an authority (`mailto:`, `data:`): the string loses its middle, never gains a `//`.
- Transcript file links (`percolator-file:`) show their workspace path (`text(forTranscriptLink:)`).
- What makes a file link (`TranscriptFileLinks`, mirrors daemon `TouchedPaths`): no `..`, `~` only as `~/`, a `:line` suffix dropped; a code span links only with a `/` and an extension (a bare name like `Foo.swift` stays code, #821: it rarely sits at the root); an explicit link to a bare name (`[x](README.md)`) still links.

## Bubble, not tooltip

- Both surfaces show `LinkDestinationBubble` (id `link-destination`, hit-testing off) at their bottom-leading corner, like a browser's status bubble. Not `.help`: an AppKit tooltip over one rect (a whole prose `Text`, the whole terminal) is asked once per entry, so moving between links inside it can keep the previous destination.

## Transcript

- `LinkRun(url:)` tags each link part of the prose `Text`; `ProseRenderer` records `DrawnLink` (run bounds + URL) into the view's `LinkRectBox` while drawing (never observed: a draw invalidates nothing).
- `linkHover(_:)` (prose rows and table cells): one modifier chain whatever `hasLinks` is (a streamed paragraph gaining a link keeps its `Text` and selection). `onContinuousHover` -> `LinkHover.moved` (cursor + `hovered`) -> on change `LinkHoverDestination.hover(_:by: LinkRectBox)`; `onDisappear` clears. A reporter clears only what it reported, so leaving one `Text` for another never blanks the other's.
- Drawn rows (ADR 0014, #739): no `Text`, no modifier. The table's one tracking area (`TranscriptTableView`) hit-tests the drawn row under the pointer (`TranscriptDrawnCell.link(at:)`, a wide table's clip at its offset) and reports with the coordinator as reporter (`hover(_:by:)`), re-asked on scroll, cleared on exit, dismantle or a new previewer. Clicks go through `LinkOpener` (the same route as the modifier's `openURL`).
- `LinkHoverDestination` = `LinkPreviewer.hover` (one per surface), reaching cells through `\.linkHoverDestination`, set by `LinkPreviewsModifier`; `AgentSurfaceView` (over `TranscriptView`) and `FilePreviewSurface` (Markdown) overlay `LinkHoverBubbleLayer`, which reads it in its own body. No previewer = no bubble.

## Terminal

- SwiftUI `onContinuousHover` on the host (SwiftTerm's `mouseMoved` is not open) -> `TerminalLinkHover`: shows once the pointer rests (`rest` 150 ms, injected clock: crossing the terminal takes no terminal lock), follows the pointer at once while shown, `contentChanged` looks again under a resting pointer. The renderer's `onScreenChange` fires on `rangeChanged` (`notifyUpdateChanges` on), `scrolled` and `sizeChanged`, so the bubble never names a link the screen no longer holds.
- `SwiftTermRenderer.linkDestination(at:)`: point (top-left origin) -> SwiftTerm's `characterIndex(for:)` at the point and at x = 0 (the column is unclamped: past the last column it would wrap onto the next row) -> `Terminal.link(at: .screen, .explicitAndImplicit)` under `terminalLock` -> `TerminalLinks.url` (http(s) only, same as click) -> `LinkDestination`. Links open only on ⌘-click (`.hoverWithModifier`), where SwiftTerm resolves explicit and implicit alike.
- SwiftTerm 1.99 exposes no `Terminal` on the view. `capture()` feeds a DSR 5 as replay at init: SwiftTerm answers through `send(source: Terminal, …)` synchronously within the parse; the override records `source` and the replay flag drops the answer. On a SwiftTerm bump re-check `SwiftTermRendererTests.overAWebLinkTheDestinationShowsEncoded` and `reachingTheTerminalSendsAndShowsNothing`; prefer a public accessor if one appears.
- SwiftTerm's own ⌘-hover preview (top-left, raw OSC 8 payload) is internal and stays. SwiftTerm makes no link of a raw non-ASCII OSC 8 target (nothing shows, nothing opens).
