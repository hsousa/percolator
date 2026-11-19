# Codex provider (#224)

Read `docs/internals/codex.md` before changing availability checks, resume/`hasConversation`, history rebuild or `CodexHistoryMirror`, catalog/identity/pre-turn account reads, sign-in, naming, attachments or notices.

- Runs `codex app-server --listen stdio://` in the workspace (newline JSON-RPC, stable surface only), with account overlay (`CODEX_HOME`) and config `env`/`agent.env`. `CodexAppServer` = short-lived server used by history, mirror, probe, identity, sign-in, naming.
- Availability = capability check (`--version` + `app-server --help`), never a version number.
- Project config (#518): a repo's `.codex/` layer is gated by Codex itself (`projects.<path>.trust_level` in `$CODEX_HOME/config.toml`; project hooks need persisted hook trust, `--dangerously-bypass-hook-trust` exists) and Percolator never sets either, so it adds no trust item. Read from 0.166's help and config schema, not from a launch test: re-check when raising the tested version.
- Config `codex.binaryPath`, `codex.allowUntestedVersion` (deprecated no-op): global-only.
- Approvals always go to the person: `thread/start`, `thread/resume`, every `turn/start` send `approvalsReviewer: "user"` (so config `auto_review` never answers). Hand-off adds `-c approvals_reviewer="user"` and `-c check_for_update_on_startup=false` (TUI update menu runs `brew upgrade`).
- percolator MCP (`CodexMcpOverrides`, `CodexToml`): `-c mcp_servers.percolator.{command,args,env}` on `app-server` (before `--listen`) and hand-off `resume` (before `--`); values TOML-encoded (Codex takes an unparseable value as a raw string). No hint: `developer_instructions` would replace config.toml's; tool descriptions only. Token never in argv (#539): `env` table omits it, `env_vars=["PERCOLATOR_MCP_TOKEN"]` forwards it from the process env (app-server: merged after config `env`/`agent.env`; hand-off: `TerminalProgram.launchVariables`, set after `agent.env`).
- Capabilities: `settingsPerTurn`, `answersPrompts` (model, effort, approval policy, sandbox ride each `turn/start`; modes `read-only`/`auto`/`full-access`; a Claude mode reads as `auto`); no live settings, tasks, slash commands, questions, cost; `terminalHandoff` (`codex resume`). `effective` model/effort follow each `turn/started`.
- Codex names the thread. Only the agent's own launch resumes; never forks on a writer conflict. Readers never resume (second writer refused; reads work from any process). History never reads rollout files nor `includeTurns`.
- `account/login/completed` on an agent connection is ignored.
- One `CODEX_HOME` can have several concurrent app-servers (agent, probe, identity, sign-in, naming); nothing serialises them, so rotating ChatGPT refresh tokens may race and sign the account out.
- Accounts/sign-in (#225): `CODEX_HOME` overlay: `../../../Accounts/AGENTS.md`.
- Fixtures (#223): `scripts/record-codex-fixture.sh schema|all|SCENARIO` records real runs (login, tokens) into `Fixtures/codex/*.jsonl` + `schema/`; never hand-edit. `CodexSchemaTests` checks methods/fields against the schema. `FakeCodex` (zsh, `Tests/PercolatorCoreTests/Support`) replays a recording launch by launch; other scenarios are built in code from `CodexRecorded`.
- Attachment placeholders follow `../../Attachments/AGENTS.md`.
