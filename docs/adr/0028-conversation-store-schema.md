# 0028. Conversation store schema: own conversation ids, item-index positions, rows rewritten until turn end, blobs by hash, head+tail tool output

- Status: Accepted
- Issue: #868 (builds on 0026)

## Context

- 0026 puts conversations in the daemon database, written from the live stream only, ids and positions fixed at insert, JSON payload the only truth. It left the row shape open.
- `Agent.conversationID` is the provider's id (Claude session id, Codex thread id); a fork mints a new one; a provider switch (#900) will put several provider ids in one Percolator conversation.
- `Conversation` folds events into `items` (absolute index = `baseIndex` + offset, used by pages and deep links) and a `toolResults` map by tool-use id. Concurrent subagents interleave: an assistant message can still gain blocks or `sentAt` after later items exist.
- Providers cut live tool result text to its first `ToolResult.maxContentLength` (32 768) characters, losing the tail (errors, test summaries). Result thumbnails ride inline (<= 4 x 256 KiB JPEG).

## Decision

A conversation record has our own UUID; provider + provider conversation id are columns (unique per provider, filled at `sessionIdentified`), with `agentID`, `startedAt`, `endedAt` (set by `agent.clear`), parent conversation + cut position (fork). An agent's current conversation is its open record, created at the first write; nothing on `Agent`, `sessions.json` or the wire names it. Item rows have position = the item's absolute index in the conversation; tool result rows are keyed (conversation, tool-use id); a per-conversation `seq` across both is the daemon order. An item row is inserted when the next item starts; a later event changing it before turn end or exit rewrites its payload (position fixed); turn end and exit flush every open row. Rebuilding `items` + `toolResults` from rows gives the live hub's exactly.

Tool result text is cut once, at the provider (`ProviderText`): head 16 Ki + tail 16 Ki characters, the omitted UTF-8 byte count in `ToolResult.omittedBytes` (optional wire field), so wire and store hold the same text. Thumbnails go to a `blob(sha256, mime, data)` table in the same database; the stored payload references them by hash.

Rejected: provider id as key (a #900 conversation spans several); one position sequence for items and results (every reader maps it back to item indexes); writing at turn end only (a crash loses the turn; long turns held in memory); write-once rows (late subagent blocks lost, rebuild != live); a smaller store-only cut (rebuild != live); inline thumbnails (rows ~1.4 MB, read on every scan); thumbnails as attachment-store files (second store to delete and back up, no transaction with the row).

## Consequences

- Positions and conversation ids are stable forever: deep links and search hits address (conversation, position) or (conversation, tool-use id).
- A row may change until its turn ends; readers of a running turn read the live hub, not rows.
- Blobs are shared by hash: deleting a conversation deletes only blobs no remaining row references.
- `ToolResult.omittedBytes` is a wire field (protocol bump); `truncated` stays for older peers.
