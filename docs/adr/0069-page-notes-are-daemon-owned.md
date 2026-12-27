# 0069. Page notes are daemon-owned and read the page through a person-only host operation

- Status: Accepted
- Issue: #261

## Context

People want to point at things in a browser tab, write notes on them and send them to an agent. Pages run in the daemon-owned CEF host, and the apps are viewers: a local Mac embeds the host's layer, every other viewer gets video. Any `cdp` operation puts the tab under agent rules, so a person's action can't use it. Pages are untrusted: their scripts can see and change anything placed in them, and their text can carry instructions for the agent. A session can have several agents, and a tab doesn't record which one opened it. Diff review comments (#1157) need the same "collect, then send" step, and simulator screens may take notes later.

## Decision

Unsent notes belong to the browser tab and live in the daemon: text, target, element details and the view's screenshot, stored so they survive a daemon restart, and published to every client of the session. The host gets a person-path operation that answers what is under a point of the viewport and one that captures the view. The lookup runs in an isolated world and never gives the tab to the agent rules. Clients draw highlights and pins natively from the returned rectangles; nothing is added to the page.

Sending is a daemon operation. It builds one prompt from the notes, an optional message and one numbered screenshot per distinct view, and hands it to the chosen agent through the ordinary prompt path. The prompt fences page text between random marker lines and says only the notes are requests. The sent message carries the notes as structured data beside its text, so clients draw a card. A browser tab stores the agent that opened it, which is the default recipient. A note's target is a tagged value, so other kinds of target can be added.

Rejected: an overlay injected into the page (the page can break it, read typed notes and imitate it); a hybrid overlay (two drawing systems to keep in step); notes kept in each client (not shared between devices, lost with the client's state); notes as composer attachments from the start (hard to edit against the page); one store for page, diff and simulator notes (would settle #1157's storage before its design); freehand drawing and source-file lookup (numbered screenshots and selectors cover the need; source lookup depends on each framework's internals).

## Consequences

- The note lookup and capture are person-only: tool connections are refused, and they never go through `cdp`.
- The page's DOM is still the page's: the daemon cleans and caps every field again, whatever the lookup script did. Form values are never read.
- Hover highlighting costs one round trip to the host, and pins must follow scrolling and layout changes.
- Notes join the prompt queue behind a pending request and never decline it: only the composer and a notification reply do.
- The structured notes on a message are persisted with the conversation: new fields stay optional, and an unknown target kind must still show its text.
- Closing a tab that holds unsent notes needs the person's confirmation; an agent's close is refused.
- #1157 reuses the prompt format and the card, not the storage.
