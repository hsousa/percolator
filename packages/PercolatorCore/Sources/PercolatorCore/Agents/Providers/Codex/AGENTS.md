# Codex provider (#224)

Read `docs/internals/codex.md` before changing availability checks, resume/`hasConversation`, launch/config/MCP overrides, capabilities, catalog/identity/pre-turn account reads, sign-in, naming, attachments, notices, fixtures, or `.codex/` project config trust.

- Availability = capability check (`--version` + `app-server --help`), never a version number.
- Approvals always go to the person: `thread/start`, `thread/resume`, every `turn/start` send `approvalsReviewer: "user"` (config `auto_review` never answers). MCP tool approvals arrive as `mcpServer/elicitation/request` (`_meta.codex_approval_kind` `mcp_tool_call`) and answer `{action}`; never refuse one with method-not-found (Codex reads that as the person rejecting, #1288).
- `.codex/` project config (#518): Codex gates it itself (`trust_level`, hook trust); Percolator never sets either, so it adds no trust item.
- The MCP token never in argv (#539: `env_vars` forwards it). No MCP hint via `developer_instructions` (it would replace config.toml's); tool descriptions only. `codex.binaryPath` global-only.
- Only the agent's own launch resumes; never fork on a writer conflict; readers never resume. History never reads rollout files nor `includeTurns`. `CodexStoredConversations` (#1728) reads only ids, folders, dates and `source`, never titles or messages.
- Several concurrent app-servers can share one `CODEX_HOME` (nothing serialises them; rotating ChatGPT refresh tokens may race and sign the account out). Percolator never shares a home with the desktop app or CLI (ADR 0054: System = `accounts/codex/default`).
- Fixtures: never hand-edit; record with `scripts/record-codex-fixture.sh`.
- Accounts/sign-in: `../../../Accounts/AGENTS.md`. Attachment placeholders: `../../Attachments/AGENTS.md`.
