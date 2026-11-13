# Composer (UI side) internals

How the agent composer field works: undo, key routing, image size menu, slash popover placement. Read on demand; rules for every change: `packages/PercolatorUI/AGENTS.md` Composer. Update in the same change that alters the behavior.

## Undo
- The coordinator owns the field's `UndoManager` and swaps in a fresh one after each SwiftUI-side change (send clear, slash pick, attach), so Cmd-Z never restores a sent prompt.
- A binding differing from the synced text while composing (marked text) discards the composition first; otherwise the prompt is sent twice.

## Keys
- `doCommand(by:)` -> `onKey(ComposerKey)` (bare keys only, not while composing) -> `handleSlashKey`.
- Unhandled Return -> `onSubmit`, which sends only while no popover is shown (`SlashPopoverRules.submitsOnReturn`). Shift-Return is always a newline.

## Image size (#271)
- Strip tile `.contextMenu` = Size ▸ (`attachment-size-<n>`, items `attachment-size-<preset>-<n>`, tests take them by title) + Remove; rules pure in `AttachmentSizeMenu`.
- `ComposerDraft.resize`: an upload -> `uploads.resize`; a stored attachment with `sourceID` -> `Hooks.derive` (failure restores the previous one). `canResize` is false after relaunch or queue Edit.
- New uploads use `Hooks.imageSize()`; `attachStored(StoredAttachment)` carries source + size.

## Slash popover
- Drawn by `SlashPopoverLayer` via `.overlayPreferenceValue` at GLOBAL frames minus the layer origin. An `Anchor`/`proxy[anchor]` gave a wrong x.
- The anchor (`ComposerAnchor`) must match the same offset AND the same text before it, else `.pending` (draw nothing).
- The side depends on geometry only (preferred height = max possible), so typing never flips it.
- Anchors are reported deferred (`anchorTask`), never in the update pass.
