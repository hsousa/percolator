# 0052. A connected Mac app draws panel pictures for the daemon

- Status: Accepted
- Issue: #1427

## Context

Agents writing panels (ADR 0050) check them with `panel_check`, which returns the validated tree as a text outline. An outline can't show spacing, truncation, tints or dark-mode contrast. The daemon has no UI toolkit and must not get one: panels are drawn by the clients' renderers in PercolatorUI (Mac and iOS). Until now every request went client → daemon; the daemon only pushed events and never asked a client to compute anything. The one answered-event flow is `person.approval` (event, then the client's `person.approval.answer` request). Frames are capped at 16 MB; agent tools already shrink pictures to the model's image limits.

## Decision

`panel_check` takes an opt-in `screenshot: true` with optional `width`, `height` (clamped) and `appearance` (light | dark, default light). After a successful run the daemon picks one renderer: a person connection of a Mac app that says it draws (`Hello.drawsPanels`: the app, not its menu bar helper) on the daemon's own host first, else the most recently active remote one, and only one whose protocol version knows the envelope. It pushes that connection alone a `panel.render` envelope (token, tree, state, size, appearance; not a hub event: no seq, never replayed). The Mac draws the real panel tab view in an off-screen window, with no selection and every action disabled, and answers with a `panel.render.answer` request (token, PNG or an error). The token is single-use and accepted only from the connection it was sent to. The daemon waits about 10 s. It answers the check with the tree as before, plus the picture or a one-line reason (no Mac connected, it disconnected, timed out, failed to draw). A missing picture never makes the check an error, and the daemon never retries on another Mac.

Rejected: always attaching a picture (slow, costs image tokens on every check, needs a Mac); a separate `panel_screenshot` tool (a second program run for the same state); sending to every Mac and taking the first answer (N renders); only a Mac on the daemon's own host (a remote host could never get a picture); uploading the PNG as an attachment (a store and cleanup step for a throwaway image); drawing only the components without the tab frame (not what a person sees); asking the person before each render (nothing new is disclosed); rendering in the daemon (pulls AppKit into Core, breaks the layering).

## Consequences

- The daemon can now ask a client to compute and answer. A new use of this needs its own connection-targeted envelope, a single-use token bound to that connection, a timeout, and a fallback answer for when no client can do it.
- A render is inert: the Mac never runs a verb, callback or `panel.act` from a `panel.render`, and the answer carries only pixels.
- iOS never renders. A daemon with no Mac app connected (headless, iOS only) answers with text only.
- Tool connections get a picture under the same scope as `panel_check`; a tool connection can't send `panel.render.answer` (person connections only).
