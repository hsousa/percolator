# 0005. Only the signed app and paired devices act as the person

- Status: Accepted
- Issue: #482

## Context

Every same-uid process on the local socket gets full authority; only `.tool` connections (`percolator-mcp`, `ToolScope`) are scoped. Agents run as the user and can reach the socket with a hand-rolled client, so an agent could pair a device, turn on remote access, loosen trust or permission modes, point a provider at another binary, or answer its own approvals. Shell ancestry, a controlling terminal, `SSH_CONNECTION` and `Hello.clientKind` are all under the agent's control. A Unix socket's `LOCAL_PEERTOKEN` describes whichever process last used the other end: connect, hand the fd to a child, exec a suspended signed binary in its place and a signature check passes. A Mach message's audit token is captured at send time and stays valid. The daemon runs as an `SMAppService` LaunchAgent from the app bundle.

## Decision

**Person** = the Percolator app or its menu bar helper, identified by code signature, plus paired remote devices (pairing was the person's approval; their key lives in the device keychain). The LaunchAgent plist declares a MachService; the daemon checks each XPC peer with `xpc_connection_set_peer_code_signing_requirement` (this build's team ID + bundle id; Release also hardened runtime; ad hoc builds: the bundle's own `CFBundleExecutable` cdhash pinned at daemon launch) and hands a passing peer a fresh single-use ticket (32 random bytes, expires after 30 s). The client sends it as optional `Hello.personTicket` on the Unix socket; the daemon consumes it, so it can't be replayed on another connection. Socket transport is unchanged. Debug (no hardened runtime, DYLD injection possible) is accepted as weaker. Scope is the wire only: an agent editing `config.json` or state files directly is out of scope (its own sandbox/permission prompts).

**Person-only requests**, in the loosening direction only (tightening stays open: deny, cancel, revoke, untrust, remote off): `pairing.approve`, `invitation.create`, `remote.configure` that enables or widens (bind/port/`allInterfaces`, `invitationOnly` off), `project.setTrust` on, `agent.setSettings` to a looser permission mode, every `host.setSetting` key (`binaryPath` can't be classified), schedules (#383). Answers are person-only and never approvable: `agent.respond` (approvals and questions), `browserSites.answer`, `person.approval.answer`. From a `.tool` connection: refused. From an unverified local client: the daemon raises `person.approval{id, summary, origin, provenance?}` to the app (sheet + notification) and paired phones; Allow once / Deny only, first answer wins, expires after 60 s or when the asker disconnects (`personDenied`). `origin` (peer PID → PTY shell's session ▸ tab, else program + tty) is display-only, never a trust input. No bootstrap window: before any person exists (app never connected, nothing paired) such requests are refused (`personRequired`). Everything that isn't person-only keeps today's authority.

**Typing provenance**: each terminal remembers in memory the last non-person connection that typed or pasted into it and when (an agent hand-off TUI's own output is not typing). A person-only request from that terminal within 30 s, or with no person typing there since, gets ", after typing from <who>" in its prompt.

Rejected: `LOCAL_PEERTOKEN` + SecCode (exec-after-connect spoof); all app traffic over XPC (second transport for the whole protocol); per-message Mach side channel (requests split across channels); protecting config/state files (changes the hand-editing model; separate effort); only the phone or only the local app as person (breaks #438 or remote Macs); hardened runtime in Debug / enforcing in Release only (dev friction vs no dev protection); gating every change to sensitive keys (blocks harmless lockdown scripts); refusing unverified clients outright (no scripted pairing); default-deny for unverified clients (every CLI use needs a policy); a bootstrap window closed by a persisted flag (state + needs-you item for an app-less setup nobody runs); Always in person approvals; modelling approvals as agent permission requests (bends the agent model and session topics).

## Consequences

- A new request kind must decide: person-only (and its loosening direction), or open. Default open, so review every addition against this list.
- `Hello.personTicket`, `person.approval*`, `personRequired`/`personDenied` are wire additions (protocol bump). Person approvals have no `NotificationKind` (`HostNotification` needs a session); clients notify from the event.
- The daemon keeps person status per connection; every connect, reconnect included, fetches a new ticket over XPC.
- Gate logic sits behind a `PersonVerifier` seam; the real signature check is verified by hand or env-gated against a signed build.
- Filesystem-level tampering by agents stays possible until a separate decision protects config and state.
