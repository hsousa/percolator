# 0039. Agents use every browser site without approval

- Status: Accepted
- Issue: #1240

## Context

Site approval (#321) asked the person before an agent's browser op on a site with no saved decision. #962 already let public sites through by default (`browser.publicSites` = `allow`), so the prompt was left for private hosts (ADR 0024) and unverified local callers (#547). It protected little. An unsandboxed agent's shell reaches localhost and the LAN anyway, and any process running as the person can decrypt the browser profile's cookies (ADR 0007). What it cost was real: a 30 s prompt shown only in a window viewing the asking session, and a dev-server exemption that guessed process trees (Claude Code runs each Bash command in its own process group, so an agent's `nohup … &` server was missed and prompted).

## Decision

Agents and unverified local callers use every site (public, loopback, LAN, tailnet) without asking. There is no site gate, no saved Allow/Deny, no allow-once, no `browser.publicSites` setting and no Settings > Browser sites pane. The daemon sends the browser host no authorized `site` with a cdp call. The browser host's isolation is unchanged (ADR 0024): an agent may load the private address it navigates to, but public pages and public initiators never reach private addresses, a private page never reaches another private host, redirects that crossed a public address are refused, and link-local stays refused for everyone. `file://` pages are unchanged (ADR 0022).

Inside the protocol window (ADR 0036) the wire surface stays. A 26.1 client gets these answers:
- `browserSites.list`: nothing saved.
- `browserSites.revoke`: `.accepted`.
- `browserSites.answer`: `notFound`.
- `host.setSetting browser.publicSites`: `.accepted`, nothing written.

The approval events, the `browserApproval` notification kind and the error codes `approvalRequired`/`siteDenied` are never produced; they stay pinned until the floor passes them. A leftover `browser.publicSites` in the global config is ignored without an issue. Migration `5-drop-browser-grants` drops the saved decisions. New clients have no approval UI, and an older daemon's prompts go unanswered (a 26.1 host must be updated).

Rejected:
- Keeping `ask` as an opt-in: one more consent mode to keep coherent for a protection the shell already bypasses.
- A hand-edited block list: an agent reaches a blocked site another way (shell, another browser).
- Fixing only the dev-server exemption (a session marker in the agent's environment): keeps a prompt that guards almost nothing.
- Keeping the sheets for 26.1 hosts: the hosts update with the app.

Supersedes ADR 0024's approval part (who approves, Allow/Deny scope, the dev-server exemption); its host isolation rules stand. Amends ADR 0007: unverified local callers and agents are no longer site-gated; the `browser.publicSites` residual becomes "any site".

## Consequences

- Accepted residuals:
  - A prompt-injected agent can read and act on any site the shared browser profile is signed in to, private hosts included (router, NAS or media-server admin pages the person signed in to inside Percolator).
  - A sandboxed agent whose shell has no network (Codex `read-only`/`auto`) reaches LAN and localhost pages through the browser without a per-site prompt. Its provider's own permission prompt for the percolator browser tools still applies: they are not pre-allowed (ADR 0035).
- The daemon must keep authorizing nothing it sends: the host trusts the address of an agent `nav`/`tab.create` as before (ADR 0024).
- A new browser request kind still decides its origin for unverified callers (ADR 0007), but never a site gate.
- Once `minimumPeer` passes 26.1, the next floor change drops `browserSites.list|revoke|answer`, `BrowserApprovalRequest`, the two events, `NotificationKind.browserApproval`, `HostSettings.browserPublicSites` and `HostSettingKey.browserPublicSites`.
