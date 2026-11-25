# Security

## Reporting a vulnerability

Report security issues privately through GitHub's **Report a vulnerability** button on this repository's Security tab, not in a public issue. Say what an attacker needs (network position, a paired device, a repo the person opens, code running as the person) and what they get.

## What Percolator protects, and what it doesn't

Percolator's daemon runs as you, and so do your terminals and agents. The full model and its accepted residuals: [ADR 0007](docs/adr/0007-threat-model.md) and [ADR 0008](docs/adr/0008-person-ticket-accept-time-binding.md); who counts as you: [ADR 0005](docs/adr/0005-person-caller-trust.md).

- **You.** Pairing devices, inviting, remote access, loosening trust or permission modes, host settings, and answering agent or site approvals are done directly only by the Percolator app (identified by its code signature over XPC, bound to its own socket connection) or a device you paired. Asked from anywhere else, such as a script, a terminal or an agent's own client, they wait for you to allow them once in the app or on a paired device.
- **Agents.** Agents talk to the daemon through a per-launch token scoped to their own session. By default they use public websites in your browser profile, signed in as you, without asking; sites you block stay blocked, local and private-network addresses need your approval (a public-looking name that resolves to one is treated as public), and the host setting "Agents can use public websites: Ask" makes every new site need it. Password, one-time-code and card fields read as hidden. This is a guardrail for well-meaning agents, not a sandbox: anything running as you can, in the end, do what you can (type into your terminals, drive the app through accessibility, edit Percolator's state, or read its host key and pair itself). For a real boundary use your agent harness's sandbox.
- **Repos.** A repo's own config (`.percolator.json` commands, environment and permission mode, its `.claude/settings.json` and `.mcp.json`) applies only after you trust the project, and again after each change. Opening a repo never runs its git hooks or fsmonitor for read-only git calls.
- **The network.** Remote access is off by default and listens only on the addresses you choose. Every device signs in over Noise with a key pinned at pairing (a six-digit code or a single-use, expiring invitation). Before signing in, a connection can only say hello or pair, within per-source and global limits. Revoking a device ends its live connections.
- **Untrusted content.** Web pages, terminal output, agent transcripts, previewed files and names from other computers are treated as untrusted. Transcripts never run HTML or load remote images without a click; links that would open something other than a web page ask first and show where they go; names are stripped of control characters.
- **Secrets at rest.** Device keys live in the Keychain as this-device-only items; the host key and paired devices list are owner-only files in `~/.percolator`. Nothing secret is logged.
- **Network use.** Percolator contacts the update feed, link previews you open, the agent providers' own CLIs and web pages you or your agents browse. It has no telemetry.

Debug and ad hoc builds are weaker (no hardened runtime). Root and anything else running as you are out of scope.
