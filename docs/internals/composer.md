# Composer (UI side) internals

How the agent composer field works: undo, key routing, image size menu, slash popover placement. Read on demand; rules for every change: `packages/PercolatorUI/AGENTS.md` Composer. Update in the same change that alters the behavior.

## Undo
- The coordinator owns the field's `UndoManager` and swaps in a fresh one after each SwiftUI-side change (send clear, slash pick, attach), so Cmd-Z never restores a sent prompt.
- A binding differing from the synced text while composing (marked text) discards the composition first; otherwise the prompt is sent twice.

## Agent change (ADR 0016, #792)
- Per-agent state = `ComposerModel` (`AgentSurfaceState.composer`): text without a draft (with one, `draft.text`), selection, notice + `noticeHeldFor`, `isSending`, slash highlight/Esc dismissal, file picker, Quick Look. Every change goes through the model with the agent's `Target` (draft, stored text, write closure), never a view `onChange` (a kept composer would read an agent switch as an edit: notice dismissed, highlight reset, a send counted).
- In flight: a send, command or attach holds its model + target, so it clears or fills only its own agent, shown or not. A queued message's Edit is applied to the model at once (`ComposerModel.restore`), never a signal for a composer to pick up.
- Draft write: debounced 150 ms in the model (`Clock` injected); a pending write writes the text current when it runs (a draft send emptied it: never the old text). Model handed another one (`ComposerModelIdentity`) flushes the old one's pending write; disappear writes the current text.
- Draft-side changes the shown composer follows only for the same draft (`ComposerDraftState`, holds the draft: a freed one's id could be reused): its own text change (stored attach, kept press's send) -> `draftTextChanged` (notice, popover; no write). A draft send's after-send step (re-pin, start error cleared) is the draft's (`Hooks.didSend`, #800), never the composer's `onSend`: a kept press resolving while another agent shows still runs it.
- File picker and Quick Look (`importing`, `previewURL`) end when the composer stops showing the agent (`endPresentations`): never reopen by themselves, never hand a result to another agent.
- Field (`ComposerFieldSync.plan`, both twins): `owner` = the model's identity. Another owner discards marked text, loads text and selection even when equal to the last synced, and swaps in a fresh `UndoManager`.

## Keys
- `doCommand(by:)` -> `onKey(ComposerKey)` (bare keys only, not while composing) -> `handleSlashKey`.
- Esc interrupts a running turn wherever Interrupt shows (`ComposerState.escapeAction`/`bindsEscapeShortcut`): in the field, an Esc `handleSlashKey` leaves (an open popover only closes); outside it, an invisible window shortcut bound only on the focused surface while the field isn't focused (a terminal or another agent in the window keeps Esc). In a full-screen key window that Esc leaves full screen instead, the turn keeps running (#895); the next Esc interrupts. The visible Interrupt keeps ⌘.. Esc otherwise goes up the responder chain.
- Unhandled Return -> `onSubmit`, which sends only while no popover is shown (`SlashPopoverRules.submitsOnReturn`). Shift-Return is always a newline.
- Type-ahead (#600): `ComposerTypeAheadMonitor` (coordinator-owned local key-down monitor, on while `typeAhead` and the field is enabled; #930: while a question card binds its keys on the focused surface, the digits of its rows stay with it, `PendingShortcuts.keptDigits`, and while any request binds there a click claims nothing, `claimsClicks`, since the card is a transcript row) makes the field first responder and lets the event go on, so the window delivers it to the field (IME/dead keys compose there; text at the field's kept caret). Keys: `ComposerTypeAhead.redirects` (no ⌘/⌃, printable, dead key by its unmodified char; never control/function keys or a plain Space, which scrolls). Responders: `takesKeys`: non-editable non-control views inside THIS surface's transcript (`ComposerTypeAheadLink`, `\.composerTypeAheadLink`, set by `TranscriptTable`; regardless of surface focus: a transcript click records none), or none/the window/a view holding the field only with surface focus; never a sheet window, never by geometry (a bottom-panel agent sits under the main one). Clicks (#889): the same monitor takes left mouse-down; one landing in THIS surface's transcript (window hit test) while focus is outside it (another surface's terminal, browser, list, or none) makes the field first responder before the click is delivered (`ComposerTypeAhead.claimsFocus`; the transcript never takes focus itself, so the other surface kept it and the typing went there unseen); a transcript selection's cell and the field keep theirs. A focused SwiftUI toolbar button may share its hosting view with text: it takes no printable keys, so nothing is lost.

## iOS field (#1075)
- `ComposerTextView` (iOS) = `ComposerFieldContainer`: `ComposerUITextView` filling it + a zero-size `ComposerTypeAheadCatcher`. Same coordinator rules as the Mac (`ComposerFieldSync`, deferred push, focus sync, deferred anchor via `firstRect`/`caretRect` in container coordinates).
- Undo: UIKit's undo can't survive storage edits made under it, so every programmatic edit (SwiftUI change, typed token -> chip, Markdown edit, Dynamic Type reload) runs through `storageEdit` (input delegate told, undo history cleared). Typing, paste, cut, deletes undo natively.
- Keys: on-screen Return = newline (Send is the button). Hardware keys via `pressesBegan` -> `ComposerPressRouting.action` (same as Mac `doCommand`: bare keys to `onKey`, Return submits, Shift-Return newline/list continue, Tab/Shift-Tab list nest, composing owns all); handled presses' ends are swallowed too. ⌘B ⌘I ⌘E ⇧⌘X = `keyCommands` with priority.
- Type-ahead: no event monitor on iOS. The catcher becomes first responder (no keyboard shown) while `ComposerTypeAhead.catcherHoldsKeys` (surface focus, field enabled + unfocused, no other first responder found by nil-targeted action `FirstResponder.current()`, no sheet presented over it), re-decided a turn after every update and focus change. A printable press (`redirects`, kept digits) focuses the field and inserts the press's characters (a dead key's first press is lost: no event to replay); others go up the chain. No click claiming (`claimsClicks` Mac-only: a touch never summons the keyboard).
- Bubble above the keyboard: SwiftUI's keyboard safe area; the transcript dismisses interactively. iOS metrics: `buttonSide` 36, field `.body` (17 pt, Dynamic Type), `fieldVerticalInset` 6. No attachments on iOS yet: typed tokens draw detached chips.

## Typed Markdown (#129)
- Rules pure in `ComposerMarkdownStyle.scan` (display text, UTF-16 runs + `Paragraph`s; shared with the iOS twin #1075): a CommonMark subset per line (fences, `>`, `#`, list markers at any indent, code spans, `*`/`_`/`~~`, escapes); inline spans never cross a line break; chips never styled. Delimiters stay visible, dimmed (`.syntax`).
- `ComposerMarkdownRestyle.apply` (both fields; Mac `restyleMarkdown()`) sets font/colour/strikethrough and, for quote lines and list items, a paragraph style (first line `quoteInset` per `>` + `listInset`; wrapped lines hang at the text after the prefix) straight on the storage (no `shouldChangeText`: no undo step; characters untouched: model text, copy and send = what was typed). Runs in `didChangeText` after `canonicalize`, before the height (measured from storage attributes), and in `loadModelText`; skipped while composing (`unmarkText` reruns it). Only stretches not already drawn right are edited (`markdownRestyles`: plain typing edits none). `typingAttributes` reset to `baseAttributes` after each pass. Plain lines may carry AppKit's default paragraph style: only indenting ones are cleared.
- Editing rules pure in `ComposerMarkdownEditing` (display offsets; edits = small insertions/deletions, never a rewrite of the selection, so chips survive), applied by `applyMarkdownEdit` as one undo step: ⌘B ⌘I ⌘E ⇧⌘X (`performKeyEquivalent`, only as first responder; toggles; several lines: each line wrapped, code = a fence; no link shortcut: ⌘K = palette, #899); Shift-Return in a list/quote = next item (number + 1), on an empty item ends the list (nested: outdents); Tab/Shift-Tab on a list item nest it under the previous item's content column (CommonMark nesting; numbered restarts at 1 or continues the new level's sibling). Tab: the slash popover first, then indent, else next key view; Shift-Tab: outdent, else previous key view. Plain Return still sends. No letter lists (not Markdown).

## Image size (#271)
- Strip tile = `AttachmentCard` (#1074; transcript rows keep `AttachmentTile`, sharing its `face` rules). Second line pure in `AttachmentCardText`: pixels of what is SENT (`sentPixels`: the upload's measure of the preset over the thumbnail's original), shared with the tooltip. Remove badge overlaps the corner inside the item's padding (the scroll view would clip an offset one).
- Strip tile `.contextMenu` = Size ▸ (`attachment-size-<n>`, items `attachment-size-<preset>-<n>`, tests take them by title) + Remove; rules pure in `AttachmentSizeMenu`.
- `ComposerDraft.resize`: an upload -> `uploads.resize`; a stored attachment with `sourceID` -> `Hooks.derive` (failure restores the previous one). `canResize` is false after relaunch or queue Edit.
- New uploads use `Hooks.imageSize()`; `attachStored(StoredAttachment)` carries source + size.

## Slash popover
- Drawn by `SlashPopoverLayer` via `.overlayPreferenceValue` at GLOBAL frames minus the layer origin. An `Anchor`/`proxy[anchor]` gave a wrong x.
- The anchor (`ComposerAnchor`) must match the same offset AND the same text before it, else `.pending` (draw nothing).
- The side depends on geometry only (preferred height = max possible), so typing never flips it.
- Anchors are reported deferred (`anchorTask`), never in the update pass.

## Session slash commands (#923)
- `/archive`, `/rename [title]`, `/diff`, `/fork` run through one `SessionSlashHooks` param (`AgentSurfaceView` -> `Composer`); `SlashSessionCommands` (derived from the non-nil hooks) gates the popover and `SlashCommandPlan`, so a host without a hook sends the text as a prompt.
- `/fork` is dropped where Fork from Here isn't offered (`SessionSlashHooks.offering(fork:)`, from `AgentSurfaceRules.offersFork`); with no finished reply the hook throws `SessionSlashError.nothingToFork`, shown inline.
- A throw keeps the draft (`ComposerModel.run`); `/archive` and `/diff` clear it at once. Bare `/rename` opens the palette's rename form.
- Every name in `ComposerCommands.builtIn` is refused in New Session (`NewSessionRules`).

## Slash order (#824)

Match tier (`PaletteMatcher`, shared with ⌘K; own `boundaries`), then host usage (`commandUsage`, decayed at build), then native, then alphabetical; `maxVisibleRows` 5, the rest scroll.

- Typing over a pending request (#930): the composer reads `pendingRequestID` when Send is pressed (a press kept for uploads keeps it, `ComposerDraft.pendingDeclining`) and passes it to `sendTyped`; the daemon declines it if still pending. A new card takes focus only from a composer that is empty or holds just the send in flight (`sendingText`).

## Sending
A draft empties as its send starts (`ComposerDraft.Hooks.clearsOnSend`; New Session alone keeps its draft until the session exists); nothing is persisted or released until the send succeeds, and a refusal brings text and chips back. The transcript draws `AgentSession.sending` faded (`.sending` row) until the conversation holds a new prompt or queued prompt; its landed row doesn't spring again. The spinner is only for a press waiting on uploads (`showsProgress`).
