# 0054. Agent accounts run in Percolator-owned homes

- Status: Accepted
- Issue: #1483

## Context

- The System account (`default` / `default:<provider>`) ran Codex and Claude in the person's real `~/.codex` / `~/.claude`. Codex rollouts there carry `originator=percolator`, `source=vscode`; app-server cannot set the source and the ChatGPT/Codex desktop app lists `cli` + `vscode`, so every Percolator Codex session showed up in the desktop app.
- Claude extra accounts kept only the login private (`.credentials.json`, `.oauth_refresh.lock`); everything else, `projects/` transcripts included, was symlinked to `~/.claude`. Codex extra accounts were already private (`config.toml`, `rules`, `skills` linked).
- Claude's macOS Keychain entry is keyed by its config dir: with any `CLAUDE_CONFIG_DIR` (even with `CLAUDE_SECURESTORAGE_CONFIG_DIR=~/.claude`) `claude auth status` reads a `Claude Code-credentials-<hash>` entry, not the System login. A private Claude home cannot share the live System login.
- Copying a login (Codex `auth.json`, the Claude Keychain entry) leaves two holders of one rotating refresh token: whichever refreshes second is refused ("refresh token already used") and signed out.
- Several app-servers sharing one `CODEX_HOME` race on refresh tokens (Percolator agents vs the desktop app / CLI).

## Decision

Every Codex and Claude account, System included, runs under a home Percolator owns: `<home>/accounts/<provider>/<id>/`, the System account at id `default` (reserved, never stored, so never a collision). Debug and Release homes are separate, so each signs in on its own. A home links from the real home only an allowlist: Codex `config.toml`, `rules`, `skills`, `AGENTS.md`, `AGENTS.override.md`, `prompts`, `plugins`; Claude `settings.json`, `CLAUDE.md`, `skills`, `agents`, `commands`, `plugins`, `hooks`, `output-styles`. Everything else (auth, sessions, transcripts, history, caches) is private; a new upstream entry stays private until added.

System homes sign in fresh through the existing login runners; `account.login` and identity reads work on System ids. A signed-out System session fails its prompt like a signed-out extra account (needs reauth, Sign in action) and never falls back to the real home. Once, at daemon startup before any agent runs, the daemon moves the Codex rollouts and Claude transcripts of every conversation it knows (ids from its database) out of the real homes into the owning account's home, records a marker, skips a target that already exists and retries a failure on the next start. Removing an account deletes its home, transcripts included.

Rejected: one-time copy of the login (the later refresher is signed out); sharing the live login (impossible for Claude, keeps the Codex race); System only for Claude (extra-account transcripts stay in `~/.claude`); denylist of shared entries (new session-like dirs leak); copying instead of moving old conversations (they stay listed in the desktop app); a setting to keep the real homes (two behaviours to test).

## Consequences

- Percolator sessions no longer appear in the desktop apps or `~/.claude/projects`; terminals and the CLIs keep the real homes, so `claude --resume` / `codex resume` in a terminal no longer sees Percolator conversations.
- Every upgrade starts with System signed out once per provider.
- The person's own files move once; Codex `history.jsonl` and its state database in `~/.codex` are left as they are.
- Invariants (record in `Accounts/AGENTS.md`): no agent, prober, reader or login of Codex/Claude runs without its account's home overlay; nothing links auth or session state; the startup move runs before any agent launches and never overwrites.
