# 0022. Local files open in browser tabs as file:// pages

- Status: Accepted
- Issue: #929

## Context

Agents write HTML mockups and want the person to see them rendered. The preview tab (ADR 0004) shows `.html` as source, and the agent hint sends static files there, so agents keep showing source. The browser host's `ClassifyUrl` refuses every scheme but http(s) (and `about:blank` for the person), and agent navigations to loopback or local-network addresses, so a local file or a local server can't reach a tab either. ADR 0007 rejects a WebView for untrusted HTML (zero-click remote loads, app UI spoofing). An agent already reads any file the person can and reaches the network through its shell and the browser tools; the read scope of ADR 0004 binds clients, not agents.

## Decision

A local file opens in a CEF browser tab as a plain `file://` page. Agents open it with `browser_open` `path` (workspace-relative or absolute; the daemon checks it exists and builds the URL). The person may open one from any client, This Mac or a paired device. The host allows the `file` scheme for main-frame navigations the daemon makes (open, navigate, reload, back/forward, restore) and for `file://` pages loading or navigating to other `file://` URLs; an http(s) page can never load, frame or navigate to `file://` (Chromium's own rule, pinned by host tests). A `file://` page reaches the network under the same rules as any agent page. No folder or touched-path scope applies inside the page: relative CSS, JS and images load. ES modules and `fetch()` of local files fail under `file://` (opaque origin); tool descriptions tell agents to bundle or inline.

Rejected:
- Rendering `.html` in the preview tab with a WebView: ADR 0007's zero-click loads and spoofing.
- A daemon-served custom scheme: a host-to-daemon request path and a second non-http case in every browser rule (site gate, CDP site check, favicons, site data) for a scope an agent can bypass with its shell.
- A loopback HTTP server: a new listening port and a hole in the one loopback rule.
- `file://` limited to the opened file's folder or the touched set: enforcement in the host (paths, symlinks) for the same bypassable scope.
- `file://` for This Mac only: a lost paired device is answered by revoking its pairing; stronger device auth is separate work.

## Consequences

- ADR 0004's read scope no longer bounds paired devices: the person on any client can view any file the host's user can read through a browser tab. Revoking a lost device is the safeguard.
- The http(s)-to-`file://` block is the security boundary here: never relax it, test it in the host.
- Browser code that assumes http(s) (site approval, CDP site check, favicon, site data, `BrowserURL.isWeb`) must decide its `file://` behaviour; the site gate never prompts for `file://`.
- Wire: `browser.open` gains optional `path`; protocol bump.
