# 0004. File previews: preview tabs and the touched-files read scope

- Status: Accepted
- Issue: #473

## Context

Agents write files the person wants to look at: a markdown spec, a generated PDF, a screenshot. Today a transcript file link does nothing useful and the Files tab previews only workspace text and images. `files.*` reads are confined to the session workspace (`Confinement`), and the same rule serves local, remote and tool connections. Agents often write outside the workspace (`/tmp`, `~/Downloads`). Only the daemon touches the filesystem; a client sees bytes only through the wire (`files.read`: one frame, text cut at 1 MiB, images/PDF at 8 MiB).

## Decision

A file is viewed in a preview tab: `Surface.preview(PreviewTabID)`, persisted in `Session.previewTabs[{id, path}]` like browser and simulator tabs. Every file has its own tab, and opening a file already open reveals its tab. The side region is the default. Clients render by type from daemon bytes: rendered markdown with a source toggle, PDF, zoomable image, highlighted code, else a placeholder. An open preview follows the file's changes. Agents open previews with `workspace_open kind:file` under ADR 0001.

A session may read its workspace plus the absolute paths its own agents touched: tool inputs (Read/Write/Edit/NotebookEdit, Codex file changes), paths in agent message text (markdown links, inline code) and `workspace_open` file paths. The daemon derives this set from conversation history it already keeps. Nothing new is persisted, the set dies with the conversation, and an archived session reads nothing. The rule is the same for local, remote and tool connections. Outside paths keep the reader's rules (`O_NOFOLLOW_ANY`, regular files only). PDFs and images up to 64 MiB are read in ranged chunks of at most 4 MiB; text previews stay cut at 1 MiB.

Rejected:
- Workspace-only reads: the common outputs in `/tmp` and `~/Downloads` could not be shown.
- Any path for This Mac only: two rules, and a client could read files no agent produced.
- A persisted touched set: schema plus cleanup for a set the history already implies.
- One reusable retargeting tab: you could not keep two files side by side.
- Reusing the Files tab: one file per session, and the tree takes the width.
- Native QuickLook: needs client-side temp copies for remote files, and is Mac-only.
- Raising the single-frame caps: the 16 MiB frame bounds them.

## Consequences

- `files.*` is no longer workspace-only: every read path must check workspace OR touched set, never a path a client merely names. A paired remote client can read what the session's agents touched outside the workspace. It already sees those paths and contents in the transcript.
- The touched set must be rebuilt after daemon restart and when history is trimmed. A path that falls out of the retained history becomes unreadable.
- `previewTabs` is persisted session state: closing a tab drops its entry, and loading drops entries the layout does not place.
- Agents may open, close and move preview tabs in their own session (`RequestHandler.allows`). `workspace_open kind:file` adds its path to the touched set.
- Live follow needs a per-file daemon watch for outside paths, held only while subscribed.
