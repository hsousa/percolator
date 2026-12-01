# 0038. Editing files: daemon-owned buffers, sequenced ops, autosave in place

- Status: Accepted
- Issue: #385

## Context

Preview tabs (ADR 0004) show a file read-only and follow its changes. The person wants to edit files in Percolator from
any client (Mac, later iOS, a remote Mac) and see two clients on one file stay in sync. Only the daemon touches the
filesystem, and remote clients reach files only through the wire (16 MiB frame). Agents edit files at the same time
through their own tools, behind their provider's permission prompts. A paired device is the person (ADR 0005, 0007)
and can already run a terminal on the host. A plain write-temp-and-rename save drops hard links, extended attributes,
ACLs and owner.

## Decision

A text file's preview tab becomes its editor; no new surface kind. The daemon owns one buffer per open file: text plus
a revision, under a buffer epoch that changes when the daemon reloads it. Clients send replace-range ops (UTF-16
offsets) against a base revision; the daemon transforms them against newer ops (plain-text operational transform, one
server), applies and broadcasts them to every subscribed client with the new revision. The transform lives in
`PercolatorProtocol`, the one rule both sides run. Each client undoes only its own ops, transformed through later ones.
On a new epoch (daemon restart, reload) a client diffs its text against the fresh buffer and resends the difference.

Saving is autosave: the daemon writes about 1 s after the last edit, on close and on drain, and only when the buffer
differs from the text last read from disk. It writes in place (`O_NOFOLLOW_ANY`, regular files only), so hard links,
extended attributes, ACLs and owner survive. A change on disk (agent, git, another app) is diffed against the last read
text and fed through the same transform as ops from a `disk` author: no dialog, both sides' edits kept, cursors stay.

Editable: UTF-8 (a BOM kept) regular files up to 4 MiB in the ADR 0004 read scope (workspace + touched paths). Each line
keeps its own line ending; new lines use the file's most common one. Edit requests are person-only (tool connections
denied). A file outside the workspace opens read-only until the person chooses "Edit anyway"; a file without write
permission stays read-only with a banner. Larger, binary or non-UTF-8 files, pipes and devices stay read-only previews.
The Files tab's preview stays read-only. Clients use native TextKit 2 with the tree-sitter highlighter.

Rejected:
- A new editor surface kind: two tabs per file and a second open/close/persist path.
- One writer at a time (write lease): no OT, but two people can't type at once.
- Buffers owned by each client, daemon only saves: no live sync, unsaved edits die with the client.
- Explicit save (dirty buffers in memory or in the database): dirty markers, close prompts, conflict UI and restart
  persistence for a gain of "edits reach disk only on Cmd+S".
- Disk wins / ask the person on external change: loses typing or blocks agents' changes from showing live.
- Shared undo in the daemon: Cmd+Z would revert an agent's change.
- Write-temp-and-rename: breaks hard links and drops metadata.
- Tool connections editing through the daemon: skips the provider's permission prompt.
- A web view editor (CodeMirror): JS dependency, second highlighter, a bridge, web content in a native pane.

## Consequences

- Every edit message is person-only; `RequestHandler.allows` must deny them for tools.
- An in-place write is not atomic: a crash mid-write can leave the file cut short.
- A half-typed edit lands on disk within a second; builds and agents may read it.
- Autosave never writes text the buffer only received from disk, so git operations are adopted, not undone.
- Buffers live while a client holds the file open, plus until their last autosave lands; nothing about them persists.
- New requests need `ProtocolFeature` gates (ADR 0036); clients without them keep read-only previews.
- iOS reuses the wire and client model with a UIKit host; agent selection tools need selections on the wire later.
