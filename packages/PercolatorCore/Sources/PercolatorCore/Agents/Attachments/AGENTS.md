# Attachments store (daemon, #130)

Read `docs/internals/attachments.md` before changing the store layout/index/recovery, sweep, fork copy, uploads, placeholder placement (`PromptSegments`), `startTurn` order, image normalising/budgets, `ingest`/`attachment.derive`, or pending-agent attachments (#907).

- `AttachmentStore` (actor): `projects/<project>/attachments/<agent local>/...`, dirs 0700, files 0600. Agent local id must pass `PercolatorPaths.isSafeFileName` (else `invalidRequest`). Dirs under `attachments/` may name no agent (pending ids): code walking them must not assume one.
- Index never silently "empty": unreadable -> `index.json.corrupt` + rebuild from disk. Read-modify-writes never interleave (no suspension between read and synchronous write).
- Nothing deletes a sent attachment except removing the project dir; archive and `/clear` keep the store. Sweep takes only unsent entries not in the stored prompt queue (queue unreadable or no database: none expire), and pending dirs only when UUID-named, unheld, with no sent entry.
- Gate: remote `attachment.read`/`derive` needs the agent's session topic (`readRefusal`). A pending agent id (#907) must be a lower-case UUID of this host that no agent has; requests refuse an id an agent has.
- `markSent` runs in `AgentSupervisor.startTurn` after every refusal (sweep never takes a file a turn is about to use).
- Placeholders: live == rebuilt text (`UserMessage.text` = `displayText`). `notFound(id)` message `No attachment <hex>` is parsed back; keep the format.
- Uploads never recreate a removed project dir (`notFound`); `UploadHolds` guard pending dirs from begin to commit/cancel.
- `ImageNormalizer`: bump `convertedName` version when conversion settings change.
