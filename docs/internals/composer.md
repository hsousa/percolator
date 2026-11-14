# Composer (UI side) internals

How the agent composer field works: undo, key routing, image size menu, slash popover placement. Read on demand; rules for every change: `packages/PercolatorUI/AGENTS.md` Composer. Update in the same change that alters the behavior.

## Undo
- The coordinator owns the field's `UndoManager` and swaps in a fresh one after each SwiftUI-side change (send clear, slash pick, attach), so Cmd-Z never restores a sent prompt.
- A binding differing from the synced text while composing (marked text) discards the composition first; otherwise the prompt is sent twice.

## Keys
- `doCommand(by:)` -> `onKey(ComposerKey)` (bare keys only, not while composing) -> `handleSlashKey`.
- Unhandled Return -> `onSubmit`, which sends only while no popover is shown (`SlashPopoverRules.submitsOnReturn`). Shift-Return is always a newline.
- Type-ahead (#600): `ComposerTypeAheadMonitor` (coordinator-owned local key-down monitor, on while `typeAhead` and the field is enabled; `AgentSurfaceView` turns it off while a pending request binds bare keys on the focused surface, `PendingShortcuts.allowsTypeAhead`) makes the field first responder and lets the event go on, so the window delivers it to the field (IME/dead keys compose there; text at the field's kept caret). Keys: `ComposerTypeAhead.redirects` (no ⌘/⌃, printable, dead key by its unmodified char; never control/function keys or a plain Space, which scrolls). Responders: `takesKeys`: non-editable non-control views inside THIS surface's transcript (`ComposerTypeAheadLink`, `\.composerTypeAheadLink`, set by `TranscriptTable`; regardless of surface focus: a transcript click records none), or none/the window/a view holding the field only with surface focus; never a sheet window, never by geometry (a bottom-panel agent sits under the main one). A focused SwiftUI toolbar button may share its hosting view with text: it takes no printable keys, so nothing is lost.

## Image size (#271)
- Strip tile `.contextMenu` = Size ▸ (`attachment-size-<n>`, items `attachment-size-<preset>-<n>`, tests take them by title) + Remove; rules pure in `AttachmentSizeMenu`.
- `ComposerDraft.resize`: an upload -> `uploads.resize`; a stored attachment with `sourceID` -> `Hooks.derive` (failure restores the previous one). `canResize` is false after relaunch or queue Edit.
- New uploads use `Hooks.imageSize()`; `attachStored(StoredAttachment)` carries source + size.

## Slash popover
- Drawn by `SlashPopoverLayer` via `.overlayPreferenceValue` at GLOBAL frames minus the layer origin. An `Anchor`/`proxy[anchor]` gave a wrong x.
- The anchor (`ComposerAnchor`) must match the same offset AND the same text before it, else `.pending` (draw nothing).
- The side depends on geometry only (preferred height = max possible), so typing never flips it.
- Anchors are reported deferred (`anchorTask`), never in the update pass.
