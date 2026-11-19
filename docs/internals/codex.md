# Codex provider internals (#224, #225, #305)

Sequences and app-server calls. Invariants: `packages/PercolatorCore/Sources/PercolatorCore/Agents/Providers/Codex/AGENTS.md`.

## Availability

- Binary resolves; `codex --version` prints `codex-cli X.Y.Z`; `codex app-server --help` exits 0 showing `Usage: codex app-server` and `--listen` (without the subcommand codex reads it as a prompt). Cached by path+mtime (timeouts not), 5 s each. `CodexProvider.testedVersions` informational (outside: still available, logged once).

## Resume and conversation check

- Launch resumes with `thread/resume`; an error answer -> `thread/start`, except "already has an active writer" -> `launchFailed` with Codex's message, `ProviderFailure.conflict`, never forks.
- `hasConversation`: metadata-only `thread/read` via a short-lived server before launch resumes; only an error answer (`thread not loaded`) or Codex exiting starts a new thread (old id -> `previousConversationIDs`); timeout/unstartable server = resumable. Threads started/resumed by this daemon run skip the check (`liveConversations`).

## History and mirror

- Rebuild takes model/effort from `thread/read` (no context usage), pages `thread/items/list` newest first to budget (keeps newest item), turn results from `thread/turns/list` (`hasTurnResults` only when every item's turn was listed). Bounded by `historyDeadline` (requests and deadline on `historyClock`; tests inject a `ManualClock`).
- `CodexHistoryMirror` (hand-off; TUI is the writer, so no resume/read): pages forward from the thread's end at start (`asc` from newest page's `backwardsCursor`, which repeats that item -> skipped; never `nextCursor`), every `max(interval, 1 s)`. A running tool item holds its cursor only while its turn is newest. Once caught up re-anchors at the newest item. Adoption = `thread/list` by cwd and `createdAt`.

## Catalog, identity, pre-turn check

- Probe order: `model/list` (hidden skipped, default first), `account/read` (plan = ChatGPT `planType`; signed out/failed -> `planRead` false, stored plan kept), `account/rateLimits/read`. Parts independent.
- Second prober `.everyAccountWhileAvailable`: default (no overlay) then stored Codex accounts not `needsReauth`; default's plan/usage under `default:codex` (also live `account/rateLimits/updated` of default-account sessions).
- Identity (`readIdentity`): short-lived server under the account's `CODEX_HOME`, `account/read` no refresh -> `.signedIn(email, planType)`/`.signedOut`, else `.unreadable`.
- Pre-turn check (`hasAccountCheck`): `account/read` on the agent's own server before each turn of a non-System pin; signed out fails the turn without `turn/start`, flags `needsReauth`, ends that server.

## Accounts and sign-in (#225)

- `CodexAccountClient` over an open server: `read`, `rateLimits()` (`rateLimits`, else `rateLimitsByLimitId.codex`; windows by `windowDurationMins`, shared with live mapping), `startChatGPTLogin()`, `cancelLogin`; throws `ProviderFailure`. Outcome = `account/login/completed` via `NotificationHook` (reader task: must not block).
- `CodexAccountLogin` (`AccountLoginRunning`): `account/login/start {type:chatgpt}` -> `authUrl`; `account/login/completed` (other `loginId` ignored; `success` -> succeeded, else failed(error)); exit after link -> failed. Pending covers resolve + spawn: cancel/removal/shutdown/newer start close the server and wait for it. Every stop after link sends `account/login/cancel` (2 s) then closes; 15-min lifetime. Ignores `loopback`; never `onNeedsCode`; `submitCode` always `invalidRequest`.

## Naming (`CodexNameOneShot`, #305)

- `thread/start {cwd, model, ephemeral: true, sandbox: "read-only", approvalPolicy: "never", approvalsReviewer: "user", baseInstructions: NamingPrompt.system}` then `turn/start {…, effort: "low", outputSchema {title, branch}}`; no tools, no approvals.
- Reads the final `item/completed` agentMessage text (bare JSON; deltas partial) and `turn/completed` status; hook polling, one last read on exit. Nil on any failure; `generateName` returns nil without launching when `CodexSettings.model(request.model)` is nil (Claude alias in legacy config).
- `namingModel`: catalog entry described "affordable", else first `-luna` id, else `fallbackNamingModel` (`gpt-6-luna`).

## Attachments and notices

- `prepareAttachments` -> `PreparedImage.file` = `ImageNormalizer.compatibleFile`; unsendable -> token replaced by text (`PromptSegments.namingUnsent`). `turn/start` `input` = `text` / `localImage{path}` parts only when attachments exist. History `localImage` -> `AttachmentResolution.pathPlaceholder`; other parts (`url` image) ignored and reset the token run; image-only messages kept (text "").
- `CodexWire.notice`: `warning`/`guardianWarning`/`configWarning` -> warning; `deprecationNotice` -> info; text capped; blank -> `[]` (`.unrecognized` for deprecation). Live only.
