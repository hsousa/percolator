# Codex provider internals (#224, #225, #305)

Sequences and app-server calls. Invariants: `packages/PercolatorCore/Sources/PercolatorCore/Agents/Providers/Codex/AGENTS.md`.

## Availability

- Binary resolves; `codex --version` prints `codex-cli X.Y.Z`; `codex app-server --help` exits 0 showing `Usage: codex app-server` and `--listen` (without the subcommand codex reads it as a prompt). Cached by path+mtime (timeouts not), 5 s each. `CodexProvider.testedVersions` informational (outside: still available, logged once).

## Resume and conversation check

- Launch resumes with `thread/resume`; an error answer -> `thread/start`, except "already has an active writer" -> `launchFailed` with Codex's message, `ProviderFailure.conflict`, never forks.
- `hasConversation`: metadata-only `thread/read` via a short-lived server before launch resumes; only an error answer (`thread not loaded`) or Codex exiting starts a new thread (old id -> `previousConversationIDs`); timeout/unstartable server = resumable. Threads started/resumed by this daemon run skip the check (`liveConversations`).

## History

- History is never read from Codex (#869: the conversation store serves it). `thread/read` (metadata only) answers the resume check (`hasConversation`), bounded by `historyDeadline` (requests and deadline on `historyClock`; tests inject a `ManualClock`).

## Catalog, identity, pre-turn check

- Probe order: `model/list` (hidden skipped, default first), `account/read` (plan = ChatGPT `planType`; signed out/failed -> `planRead` false, stored plan kept), `account/rateLimits/read`. Parts independent.
- Second prober `.everyAccountWhileAvailable`: System (its own home, ADR 0054) then stored Codex accounts not `needsReauth`; default's plan/usage under `default:codex` (also live `account/rateLimits/updated` of default-account sessions).
- Identity (`readIdentity`): short-lived server under the account's `CODEX_HOME`, `account/read` no refresh -> `.signedIn(email, planType)`/`.signedOut`, else `.unreadable`.
- Pre-turn check (`hasAccountCheck`): `account/read` on the agent's own server before each turn of every pin (System included, ADR 0054); signed out fails the turn without `turn/start`, flags `needsReauth` (System: `flagSystemNeedsReauth`), ends that server.

## Accounts and sign-in (#225)

- `CodexAccountClient` over an open server: `read`, `rateLimits()` (`rateLimits`, else `rateLimitsByLimitId.codex`; windows by `windowDurationMins`, shared with live mapping), `startChatGPTLogin()`, `cancelLogin`; throws `ProviderFailure`. Outcome = `account/login/completed` via `NotificationHook` (reader task: must not block).
- `CodexAccountLogin` (`AccountLoginRunning`): `account/login/start {type:chatgpt}` -> `authUrl`; `account/login/completed` (other `loginId` ignored; `success` -> succeeded, else failed(error)); exit after link -> failed. Pending covers resolve + spawn: cancel/removal/shutdown/newer start close the server and wait for it. Every stop after link sends `account/login/cancel` (2 s) then closes; 15-min lifetime. Ignores `loopback`; never `onNeedsCode`; `submitCode` always `invalidRequest`.

## Naming (`CodexNameOneShot`, #305)

- `thread/start {cwd, model, ephemeral: true, sandbox: "read-only", approvalPolicy: "never", approvalsReviewer: "user", baseInstructions: NamingPrompt.system}` then `turn/start {…, effort: "low", outputSchema {title, branch}}`; no tools, no approvals.
- Reads the final `item/completed` agentMessage text (bare JSON; deltas partial) and `turn/completed` status; hook polling, one last read on exit. Nil on any failure; `generateName` returns nil without launching when `CodexSettings.model(request.model)` is nil (Claude alias in legacy config).
- `namingModel`: catalog entry described "affordable", else first `-luna` id, else `fallbackNamingModel` (`gpt-6-luna`).

## Attachments and notices

- `prepareAttachments` -> `PreparedImage.file` = `ImageNormalizer.compatibleFile`; unsendable -> token replaced by text (`PromptSegments.namingUnsent`). `turn/start` `input` = `text` / `localImage{path}` parts only when attachments exist. History `localImage` -> `AttachmentResolution.pathPlaceholder`; other parts (`url` image) ignored and reset the token run; image-only messages kept (text "").
- `CodexWire.notice`: `warning`/`guardianWarning`/`configWarning` -> warning; `deprecationNotice` -> info; text capped; blank -> `[]` (`.unrecognized` for deprecation). Live only. A config warning arrives as `configWarning` (at `initialize`) and again as `warning` with the same text (at `thread/start`, 0.166): a connection shows it once.

## Limits

- `account/rateLimits/updated` -> `usageWindows` + a `limitReached` only when it changes. A full window (`usedPercent` 100) is its limit (`.session`/`.weekly` + `resetsAt`). `rate_limit_reached` with none full (rounded, or a sparse snapshot) -> the fullest window seen on this connection (`fullestWindowLimit`, five-hour on a tie), so auto-resume has a reset time (#1504); `workspace_*` types -> `.other`. A turn failed `usageLimitExceeded` uses the snapshot's limit, else the fullest window; `rateLimitExceeded` without one -> `.other`.

## Launch, config, capabilities (moved from Codex/AGENTS.md)

- Runs `codex app-server --listen stdio://` in the workspace (newline JSON-RPC, stable surface only), with account overlay (`CODEX_HOME`) and config `env`/`agent.env`. `CodexAppServer` = short-lived server used by history, probe, identity, sign-in, naming.
- Project config (#518): a repo's `.codex/` layer is gated by Codex itself (`projects.<path>.trust_level` in `$CODEX_HOME/config.toml`; project hooks need persisted hook trust, `--dangerously-bypass-hook-trust` exists) and Percolator never sets either, so it adds no trust item. Read from 0.166's help and config schema, not from a launch test: re-check when raising the tested version.
- Config `codex.binaryPath`, `codex.allowUntestedVersion` (deprecated no-op): global-only.
- percolator MCP (`CodexMcpOverrides`, `CodexToml`): `-c mcp_servers.percolator.{command,args,env}` on `app-server` (before `--listen`); values TOML-encoded (Codex takes an unparseable value as a raw string). No hint: `developer_instructions` would replace config.toml's; tool descriptions, and how the project's work lands through `PERCOLATOR_MCP_LANDING` into the MCP server's `instructions` (ADR 0065). `env` table omits the token, `env_vars=["PERCOLATOR_MCP_TOKEN"]` forwards it from the process env (merged after config `env`/`agent.env`). `default_tools_approval_mode="approve"` pre-allows every percolator tool (ADR 0042).
- MCP approvals (#1288): `mcpServer/elicitation/request` with `_meta.codex_approval_kind: "mcp_tool_call"` (`tool_params`, `message` "Allow the X MCP server to run tool …", empty form schema, no item id) -> permission card `mcpToolCall` tied to the newest open `mcpToolCall` row of that server; Allow `{action:"accept",content:{}}`, Deny `{action:"decline"}`. Other elicitations (data forms, `url`) -> `{action:"cancel"}` + warning notice. Fixtures `mcp-approval-accept|decline` (recorder sends `approvalsReviewer:"user"`, else a config `auto_review` answers).
- Capabilities: `settingsPerTurn`, `answersPrompts` (model, effort, approval policy, sandbox ride each `turn/start`; modes `read-only`/`auto`/`full-access`; a Claude mode reads as `auto`); no live settings, tasks, slash commands, questions, cost. `effective` model/effort follow each `turn/started`.
- Codex names the thread. Only the agent's own launch resumes; never forks on a writer conflict. Readers never resume (second writer refused; reads work from any process). History never reads rollout files nor `includeTurns`.
- `account/login/completed` on an agent connection is ignored.
- Fixtures (#223): `scripts/record-codex-fixture.sh schema|all|SCENARIO` records real runs (login, tokens) into `Fixtures/codex/*.jsonl` + `schema/`. `CodexSchemaTests` checks methods/fields against the schema. `FakeCodex` (zsh, `Tests/PercolatorCoreTests/Support`) replays a recording launch by launch; other scenarios are built in code from `CodexRecorded`.
