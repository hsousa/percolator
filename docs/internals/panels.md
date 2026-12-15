# Panels

Native panels (ADR 0050): a program prints a view tree; Mac and iOS draw it with these components. This part is the
design spec renderers implement; the wire types (#1416), runner (#1417) and refresh (#1418) add their own parts.

Homes: tint rule `PercolatorUI/Panels/PanelTint.swift`, sizes `PanelGeometry` (`\.panelGeometry`: `.mac`, `.touch`),
fixture `Resources/Panels/PanelGallery.json` read through `PanelGallery`. Renderers never use a literal size or colour.

## Wire (#1416)

- The tree is `PanelTree` (PercolatorProtocol `PanelTree.swift`, `PanelComponents.swift`): one Swift type per component
  below, field names as this spec and the gallery write them. Decode is tolerant: a node, toolbar item, form field or
  accessory of an unknown kind, or a known one missing a required field, decodes as `.unknown(kind:raw:)` (the
  placeholder, re-encoded unchanged); a bad list entry is dropped; a bad optional field, unknown role or style, or a tint
  that isn't `#RRGGBB` reads nil. `PanelGalleryTests` decodes every gallery page with only the unknown page's body a
  placeholder.
- A tab is `Surface.panel(PanelTabID)` with its `PanelTab` (panel name, opener's props, toolbar state, each <= 16 KiB of
  JSON, <= 32 tabs) in `Session.panelTabs`; `panel.open` reuses the tab with the same panel and props. Opens in main
  (siblings join each other, `SessionLayout.openingRegion`); `layout.apply` `closeTab` removes it; a load drops tabs the
  layout doesn't place.
- `panel.view` (request and event, full replacement, coalesced per tab) carries the last good tree, `running` and the last
  run's `PanelRunError`. Clients don't mirror it: `DaemonStore.panelViews()` streams it.
- `panel.act` carries a `PanelUserInput` (action with rows, submit, check, move, lazy detail): person only (`PersonOnly`
  `.answer`, tools denied). All `panel.*` need `sub session:<id>` on a remote connection.

## Rules for every component

- Semantic only: a panel names roles, never fonts, sizes, spacing or free colours. Fonts are system text styles
  (title `.headline`, subtitle `.subheadline` secondary, accessories `.callout` secondary, badges `.caption` semibold),
  so Dynamic Type and the Mac's text size setting scale everything.
- Colour comes from two places only: system label/fill colours, and `PanelTint` (a node's tint or role). Selection
  uses the system selection colour; it never recolours tints.
- `role` is only ever a colour (badges, icons, detail values, `PanelTint.Role`): `neutral`, `info`, `success`,
  `attention`, `error`, `merged`, each the system colour of the matching status token (`Tokens.swift`) run through the
  tint rule, so contrast holds like any tint. Where both are allowed (icons), `role` wins over `tint`. Buttons and
  actions take a `style` instead: `primary` or `destructive`. A colour is never the only cue: a badge has text, an
  icon has a label.
- Native controls: renderers draw with the platform's own (SwiftUI `List`, `Form`, `Picker`, `.searchable`,
  `.swipeActions`, context menus, `confirmationDialog`); this spec says what goes where, the platform draws it.
- Action verbs are #1424's; the one this spec relies on beyond ADR 0050: `open.file` takes optional `line` and
  `column` (1-based) and opens the file there (test failures, review comments).
- Busy: any action button (toolbar, row, detail, form submit) whose callback runs shows a small progress view in place
  of its symbol and ignores clicks until the run answers; the rest of the panel stays usable.
- Text never wraps unless noted: one line, tail truncation, the full text in `.help` (Mac) and the accessibility label.
- Every tappable thing is at least `minHitTarget` (44 pt on touch).
- Motion: expand/collapse, inline detail, moved cards and inserted/removed rows animate via
  `Motion.toggle(reduceMotion:)`; a redraw from a new tree animates only rows whose id changed place.
- Ids: renderers set them inside the views (`panel-…`, below); ids come from node ids, never titles or indexes, except
  actions (`panel-action-<owner id>-<n>`, n = position).
- Light/dark: every colour is an appearance pair; screenshot tests run the gallery in both.
- Unknown node or field: a neutral placeholder ("Needs a newer Percolator", symbol `questionmark.square.dashed`,
  id `panel-unknown`) in the node's place; siblings draw normally.

## Tint

One `#RRGGBB` on badges, row/tile/card icons and board column accents; nil or anything else = `PanelTint.neutralHex`.
Per appearance, `PanelTint.pair` gives:

- fill: the tint washed over the background (14 % light, 20 % dark), opaque; behind badges.
- text: the tint, stepped towards black (light) or white (dark) until it reads on the fill at 4.5:1.
- accent: the tint, stepped the same way until it reaches 3:1 on the background; icons and column bars.

The background checked is the hardest surface a panel sits on (`#ECECEC` light, `#2C2C2E` dark). A tint that already
passes stays exactly as given. `PanelTintTests` checks every tint on a 216-colour grid plus presets and extremes.

## Toolbar

- Anatomy: a bar at the top of the panel; leading controls in order, `primary` button last at the trailing edge.
  Kinds: segmented, picker (menu-style, its title as label), search (field), button (symbol + title; icon-only on
  Mac when the bar is narrow, title in `.help`), toggle (button-style, filled when on).
- Spacing `toolbarSpacing`, padding `toolbarPadding`. Overflow: controls that don't fit fold into a trailing `…` menu
  from the end, the primary button and search last.
- States: disabled (dimmed, no hover, `isEnabled` false), pressed, on/off for toggles, busy (a button whose callback
  runs shows a small progress view in its symbol's place; the bar stays usable).
- Keyboard: ⌘F focuses search; Esc in search clears it, then leaves it. Values reach the daemon on change (search
  debounced by the client).
- Ids: `panel-toolbar-<id>`; buttons without id `panel-toolbar-button-<n>`.
- iPhone: segmented stays on top under the navigation title; picker, toggles and buttons move into the navigation
  bar's `…` menu; search becomes the navigation bar search field; primary button = trailing bar button. iPad: as Mac.

## List, section, row

- List: one scrolling column; `selection` none, single or multi. Mac `List` inset style; touch inset grouped.
- Header: an optional `header` of up to two nodes, each a detail (a summary strip: title, subtitle, fields; no
  paragraph) or a form (inline add: usually one text field and its submit, laid out on one line when it fits). It
  scrolls with the list above the first section. Ids `panel-header-<n>`.
- Section: optional title (`.headline` small caps none; system section header), footer (`.footnote` secondary),
  `collapsible` with a disclosure button (plain `Button` header, never `DisclosureGroup`), `collapsed` initial state
  kept per client. Empty section: `emptyText` in secondary on one row, or the section hides when it has none.
- Row anatomy: [check] [icon] title / subtitle / body [badges] [accessories] [actions on hover]. Icon: SF Symbol in an
  `iconSlot` square, accent of its `role` or `tint` (secondary label without either). Title one line; subtitle one
  line secondary; `body` (plain text: a comment, a test message) wraps under them to at most 4 lines in `.body`
  secondary, then truncates (full text in the detail, help and accessibility label); a row with a body always lays
  out stacked.
- Check: `check: {value, action}` draws a leading native checkbox (Mac `.checkbox` toggle, touch a circle that fills),
  before the icon. Clicking it flips it at once and runs its action with the row id; it snaps back if the run fails.
  It never selects the row. Checked rows keep their text as is (the program may restyle them). Id
  `panel-check-<row id>`; Space toggles the selected row's check when the row has no detail.
  Badges: capsules, `badgeHorizontalPadding`/`badgeVerticalPadding`, fill + text from the tint or role; at most
  `maxBadges`, the rest as one `+N` neutral badge (`PanelGeometry.visibleBadges`) whose help lists them.
  Accessories, trailing, `rowSpacing` apart: text, date (relative, "2 d", absolute in help), count (number + optional
  symbol), symbol (with a required `label`), progress (a small ring 0...1; without a `value`, a spinner: running,
  length unknown).
- Layout by row width (`PanelGeometry.rowLayout(width:)`, from `inlineRowMinWidth`: Mac 420, touch 560): `inline`
  is the one line above; `stacked` (iPhone, narrow iPad and Mac regions) gives the title its own line so it never
  shares a narrow width: line 1 title (up to 2 lines on touch) with the first date accessory trailing, line 2 the
  subtitle (up to 2 lines), line 3 badges then the other accessories (omitted when the row has none). The icon spans
  the lines, top-aligned; actions and the chevron stay trailing, centred.
- Truncation order as width shrinks, either layout: subtitle, then badges (fold into `+N`), then accessories (text
  first, date last), then title. The icon never shrinks.
- States: hover (system row highlight, actions appear), selected (system selection; tints keep their colours on Mac
  unless emphasised selection makes text white: then badges keep their fill and icons turn white), disabled (dimmed,
  not selectable, actions hidden), loading detail, pressed.
- Actions: Mac shows them as icon buttons trailing on hover and on the selected row (`rowActions: .hover`), all of them
  in the context menu; touch: swipe (first action leading the trailing swipe; a destructive one never full-swipes) and
  the context menu. A `confirm` shows a native alert/confirmation dialog with its title, message and button
  (destructive when the action's style is); otherwise nothing asks.
- Detail: a row's `detail` is one of detail, form (a reply, an edit), empty, loading or error. It shows when the row is
  selected (Mac and iPad, `detailSplitMinWidth` and wider: beside the list as a split; narrower Mac: below the list;
  iPhone: pushed). `lazyDetail` asks the program on selection: a loading state until it answers, an error with Retry
  if it fails.
- Click and tap (one rule): a click or tap selects the row (selection `none`: does nothing but show the detail, if
  any). Double-click or ↵ runs the row's first action. iPhone: a tap on a row with a detail pushes it; on a row
  without one it runs the first action; long-press opens the context menu. A tile or card follows the same rule.
- Keyboard: ↑/↓ move selection, ⇧↑/⇧↓ and ⌘-click extend (multi), ↵ runs the row's first action, Space toggles the
  detail, ⌘⌫ runs a destructive action only through its confirmation. Multi selection: toolbar buttons act on the
  selection (count in their title, "Label 3").
- Accessibility: a row is one element (`.combine`): label = title, subtitle, badges, accessories in order; value =
  selected; actions as accessibility custom actions. Ids `panel-section-<id>`, `panel-row-<id>`,
  `panel-action-<row id>-<n>`.

## Detail

- Anatomy: title (`.title3`), subtitle, label/value fields in a two-column grid (labels trailing-aligned secondary on
  Mac, stacked on iPhone), a plain-text paragraph (selectable, wraps, never Markdown or links beyond detected URLs),
  actions as buttons in a row (style primary = prominent, destructive = destructive button role), wrapping to lines.
- Field value may carry a role (coloured text via `PanelTint`, plus its text), `monospaced`, or `format: date`.
- `monospaced: true` draws the paragraph in the monospaced system font, no wrapping, scrolling sideways, on a
  secondary fill (stack traces, a diff hunk, a short log tail). Long logs belong in `terminal.run` or a browser tab.
- Padding `detailPadding`; content capped at `ContentWidth.statePanel` × 2 and leading-aligned in wide panes.
- States: loading (the loading node in its place), error (error node with Retry).
- Ids `panel-detail`, `panel-detail-field-<n>`, `panel-action-detail-<n>`.

## Form

- Anatomy: optional title, fields in order, a submit button (prominent, trailing) and optional cancel (clears to the
  tree's values). Mac `Form` grouped style; touch inset grouped.
- Fields: text (one line), textarea (grows to 6 lines, then scrolls), picker (menu), segmented, toggle. Each: label,
  placeholder, `help` (footnote under it), `required` (label gets a trailing `*`, accessibility "required"; submit is
  disabled until every required field has text), `disabled`, `error` (red footnote under the field, field gets an
  error border and accessibility hint; the first errored field takes focus after a submit).
- States: editing, submitting (submit shows progress, fields disabled until the answer), submitted (the new tree).
  Values live in the client until submit; a redraw keeps typed values for fields whose id stays.
- Keyboard: Tab/⇧Tab between fields, ↵ submits from a text field, ⌘↵ from a textarea, Esc cancels.
- Ids `panel-form-<id>`, `panel-field-<id>`, `panel-submit`, `panel-cancel`.

## Grid

- Tiles in an adaptive grid (`gridTileMinWidth`, `gridSpacing`), each a rounded card (`tileCornerRadius`, secondary
  system fill): icon (accent, large symbol) top-leading, badges top-trailing, title (two lines, then truncates),
  subtitle (one line). Click, double-click and tap follow the row rule (List: Click and tap); all actions are in the
  context menu.
- States: hover (lifted fill), selected (accent border), pressed, disabled.
- Keyboard: arrows move, ↵ first action. Ids `panel-tile-<id>`.

## Board

- Columns side by side (Mac `boardColumnWidth`, `boardColumnSpacing`, scrolling sideways); each: an accent bar
  (`columnAccentHeight`, the column tint's accent), title + card count, `limit` shown as "3/2" in `attention` when over,
  cards stacked (`cardSpacing`). Empty column: `emptyText` in secondary in a dashed drop area.
- Card: like a tile but full column width, `cardPadding`, `cardCornerRadius`: icon, title (three lines), subtitle,
  badges, accessories.
- Moving: drag a card onto a column (or between cards) sends the board's `move` callback with card, from, to and index;
  the card moves at once and snaps back if the run fails. `droppable: false` columns refuse drops (no highlight).
  Keyboard: arrows between cards, ⌥⌘←/→ move to the next droppable column; every card has "Move to…" in its menu.
- iOS (`boardLayout: .pages`): one column per page with a column picker on top (segmented up to 4, menu beyond);
  drag works within the page and onto the picker's segments; "Move to…" always.
- Ids `panel-column-<id>`, `panel-card-<id>`.

## Empty, loading, error

- As a body or a detail. Empty: `ContentUnavailableView` (symbol, title, message, optional action button) with
  `emptyStateFill()`, capped at `ContentWidth.statePanel`. Loading: a centred `DelayedProgressView` with an optional
  title. Error: `exclamationmark.triangle` in `statusError`, title, message (selectable), Retry when `retry` is set
  (reruns the last event).
- A failed run of the program is not this node: the daemon keeps the last tree and the renderer shows a banner above it
  (#1418).
- Ids `panel-empty`, `panel-loading`, `panel-error`, `panel-retry`.

## Root badge

The tree's `badge` (text plus a role or tint) draws on the panel's tab like other tab badges (count style, capped at
"99+") and in the panel's row in Settings. Accessibility: part of the tab's label.

## Gallery coverage

`PanelGallery.coverage` is THE list of component states, one key per state above (`root.badge`, `toolbar.*`,
`list.*`, `detail.*`, `form.*`, `grid.*`, `board.*`, `state.*`, `unknown.node`); `PanelGalleryTests` checks the pages
cover it exactly and that every node, toolbar, field and accessory kind and every role appears. A new component or
state adds a key, a page entry and its bullet here. Client-only states (hover, selection, focus, pressed, busy,
collapsed) aren't data: screenshot tests apply them to the gallery pages.
