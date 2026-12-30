# 0007. Threat model and accepted residuals

- Status: Accepted; browser site approval superseded by 0039; remote images in panel details amended by 0071
- Issue: #486
- Amended in place: #962 (agents use public websites without approval by default)

## Context

The repo goes public (#313); attackers read the code. ADR 0005 settled who acts as the person on the wire but no document states the whole model: who is trusted, what each party may do, which weaknesses are accepted. The pre-publication audit (#486) found gaps where an agent or a repo reaches person authority without the wire (invitation secret readable by any local client, person ticket relayable through a swapped socket, repo-local config always trusted, a repo's `.claude/settings.json` loaded untrusted), and where untrusted content acts without a click (transcript HTML and remote images).

## Decision

**Parties and authority.**
- **The person** = the signed app or menu bar helper holding a ticket bound to its own socket connection, plus paired remote devices (ADR 0005). Only the person does person-only requests.
- **Unverified local clients** (same uid, no ticket): ADR 0005's open authority, except the browser: navigate/back/forward/reload/input/media/inspector/viewer requests and `browser.native.answer` from such a connection run with agent origin (site-gated; inspector and native answers refused). Site approval then binds every non-person caller, not only `percolator-mcp`.
- **Agents on public websites** (#962): the global config's `browser.publicSites` is `allow` (default) or `ask`. With `allow`, the session's agent uses a public site that has no saved decision without approval. A saved Deny binds; private hosts (ADR 0024) and unverified local clients are approved as before; an invalid value, an unreadable global config, an unusable grants file or an unreadable grant entry of the project means ask. Repo files can't set it; changing it with `host.setSetting` is person-only.
- **Tool connections** (`percolator-mcp`, per-launch token): their session only (`ToolScope`).
- **Network peers**: before sign-in only hello, pairing (code or single-use invitation) and nothing else; pre-admission memory, rate and slots bounded per source (IPv6 by /64) and globally. Code pairing stays on by default, hardened (global cap on unknown-key handshakes, pairing sheet Return = Deny, cooldown after Deny).
- **Repos and files agents open**: untrusted until the person trusts the project. Trust covers `.percolator.json` gated keys, the repo-local file's gated keys, and the repo's `.claude/settings.json` + `.mcp.json`; untrusted projects launch Claude with `--setting-sources user`. Read-only daemon git calls neutralise repo config execution (`core.fsmonitor`, `core.hooksPath`); `worktree add` keeps the repo's hooks.
- **Content** (web pages, terminal output, transcripts, previewed files, names from remote hosts and devices): inert. Markdown never runs HTML/JS and never fetches a remote resource without a click, whichever renderer is used. Non-web links and files ask first and show the destination; only plain documents open, after resolving aliases. Names and titles from elsewhere are cleaned on arrival (controls, bidi, line separators, byte-capped).

**Person ticket binding** (refines ADR 0005): the socket connection comes first; the daemon hands it a nonce; the app returns the nonce over XPC; the daemon issues a ticket only if the XPC message's audit-token pid and pidversion equal that connection's accept-time peer. A ticket redeems only on the connection it was issued for.

**Repo-local file** (`.percolator.local.json`): its gated keys apply only while their hash equals the daemon's last own write or the person's trust; any other change (an agent's edit in its cwd, a hand edit) goes through the trust prompt like `.percolator.json`. Trackedness is decided on the exact on-disk name, case-insensitively.

**Accepted residuals** (documented, not fixed):
- root; anything unsandboxed running as the person can do what the person can: edit `config.json`, `devices.json`, `host.key` (and so pair itself), type into terminals (including an agent TUI's own permission prompt), drive the app through accessibility, decrypt the browser profile's cookies (CEF mock keychain).
- Direct edits to global `config.json` are not surfaced (outside every agent's workspace).
- With `browser.publicSites` = `allow`, a prompt-injected agent can read and act on any public site the browser profile is signed in to, unless the person blocked it (#962). A public site can be blocked only from a prompt, so only while the setting is `ask`.
- Private hosts are told apart by the address text (ADR 0024): a public-looking name that resolves to this Mac or the private network (`*.nip.io`, a router's own domain, DNS rebinding) counts as public, so under `allow` it needs no approval, and a Deny saved for the address doesn't bind it (#962).
- Debug, ad hoc and development-signed builds are weaker (DYLD injection, cdhash pinning).
- Git filter drivers from a planted `.git/config` (an archived repo, not a clone).
- A project may be `~` or `/` (the person's choice; warned, not refused).
- Push relay (#281) and Linux (#214) are out of the model until they ship.

Rejected: scoping every unverified local client as an agent (every CLI use needs a policy; supersedes ADR 0005); accepting the ticket relay as a filesystem residual (it defeats ADR 0005's mechanism itself); moving gated local keys into daemon state (breaks hand editing); never loading project `.claude` settings (breaks shared hooks); a sandboxed WebView for transcript HTML (the image leak stays zero-click); invitation-only or no code pairing (removes the no-link flow); a tripwire on global `config.json` (same reach as every other state file); refusing `~` as a project.

#962: asking on every new public domain (the behaviour before) interrupted ordinary research on a single-user machine, and an agent already reaches the public web from its shell; what it newly gets is the browser profile's signed-in sessions, accepted above. Rejected: asking only before page actions (signed-in pages still readable); asking only for signed-in sites (a login cookie can't be told from any other).

## Consequences

- Each finding is its own issue under the security-hardening epic, which blocks #313. `SECURITY.md` is the public summary and links here.
- A new request kind decides person-only (ADR 0005) and, if it acts on the browser, its origin for unverified callers.
- A new repo-controlled file that changes what agents or the daemon execute joins the trust items.
- A markdown renderer (#376) must meet the content rule before it ships.
- Wire: connection nonce for ticket binding is a protocol bump.
