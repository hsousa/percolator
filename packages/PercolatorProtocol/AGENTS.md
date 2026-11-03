# PercolatorProtocol

Wire models, envelopes, frame codec, transport, Noise. No deps. Version/bump rules: root `AGENTS.md`.

- `Noise/` (`SecureTransport`, `HandshakeState`, `InvitedHandshake`): `Noise_XX_25519_ChaChaPoly_SHA256` on CryptoKit; `FrameTransport` decorator for remote connections (never the local socket); verified against cacophony vector. Invited variant `Noise_XXpsk0_25519_ChaChaPoly_SHA256` (#176): no external vector; property tests + fixed-ephemeral regression vector generated from this impl.
- `ProviderID` here (`CodingKeyRepresentable`, so `[ProviderID: X]` is a JSON object).
- `PromptQueue`: `maxItems` 20, `maxTotalTextBytes` 1 MiB across items (past either → `invalidRequest`); decode drops items past limits or with id over `maxIDBytes`, keeps rest; `maxEncodedBytes` ~6 MiB (every byte escaped) keeps queue + 4 MiB conversation window under 16 MiB frame.
- `PromptExcerpt.make` (placeholder session names; shared so sheet agrees). `LiveWork` shared with daemon version-mismatch counting. `PercolatorHome`, `TintHex`.
- `WireSurfaceTests` also pins `ConversationItem` `type` strings (`conversationItemSurfaces`, from 47: user, assistant, turnResult, processExit, notice, unrecognized).
- `AgentNotice` (#246, v47): `AgentNoticeLevel` decodes unknown string → `.info`, non-string level fails decode → enclosing `AgentEvent`/`ConversationItem` becomes `.unrecognized`; `AgentNoticeLevel(provider:)` maps provider strings (`warn`/`warning`, `error`, else info).
- `session.fork` (51, #147): `SessionForkParams{sessionID, agentID, messageID (API msg id), workspace: ForkWorkspace(.same|.newWorktree(branch)), name}` → `.sessionCreated`; `ProviderInfo.fork` (missing = false); `forkPointNotFound`.
