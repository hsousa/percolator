# 0003. Browser inspector: frontend surface over a host loopback bridge

- Status: Accepted
- Issue: #399

## Context

#320 removed the per-client WKWebView tab and its Web Inspector. Daemon browser tabs are CEF pages in `Percolator Browser Host.app`. That app is background-only and never key or frontmost, nothing native opens from it, and `window_guard` hides every window that is not a `PBHShadowWindow`. Clients view a tab through its CAContext id (this Mac) or an H.264 media stream (remote). Each page has one in-process DevTools session (`SendDevToolsMessage`), shared by agent `cdp`, `appearance`, `remoteinput` and the screencast. The host rules forbid a remote debugging port. Agent `cdp` is filtered by `cdp_policy` (no `Network.*`/`Storage.*`). CEF `ShowDevTools` into an embedder-owned child window trips a Chromium CHECK, as another app measured.

## Decision

The inspector is its own CEF browser surface in a parked `PBHShadowWindow`. It loads the bundled frontend `devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:<port>/<path>`. Clients view it and send it input exactly like a tab (CAContext id on this Mac, media + `remoteinput` remote). The host serves the frontend's WebSocket on a loopback listener with a random port. Each inspector gets one path carrying a 128-bit secret, compared in constant time and accepted once. The listener is not Chromium's remote debugging port: it has no `/json` and no target list, and reaches only the one page the secret names. Frontend messages go to that page's existing DevTools session as the person, bypassing `cdp_policy`, so the person gets full DevTools including Network and Storage.

The session stays shared. The host routes replies by message id and events by the domains each side enabled. It swallows a `*.disable` while the other side still needs that domain. Events of domains only the inspector enabled never reach the daemon's `cdp{m}`. Opening the inspector is not a takeover, and agent ops continue; a debugger pause makes them time out like a hung page. There is at most one inspector per tab, owned by the daemon as live state (never persisted), and it closes with the tab, on crash, host restart or daemon restart. Open/close are person-only requests; the inspector is never a `BrowserTab`, and no tool op can address it. Navigations of the inspector away from `devtools://` are blocked; its http(s) popups become new person browser tabs.

Rejected: `ShowDevTools` (CHECK in a child window; a visible host window breaks background-only); a Mac-side bundled frontend (third-party bundle, version skew with CEF, person CDP on the wire); a daemon-side WebSocket (extra hop, DevTools volume on the control line); a renderer-injected `InspectorFrontendHost` shim (new helper code, unmeasured); refusing agent ops while the inspector is open; running the inspector through `cdp_policy`.

## Consequences

- The host owns a loopback TCP listener: the one stated exception to "no debugging port". The secret is never logged and never leaves host and frontend. A wrong path or a reused path is closed without a reply.
- A host-side routing unit is now on the critical path for agent isolation. It must be pure, table-tested, and fail closed: an event with no known recipient is dropped, never forwarded to `cdp{m}`.
- A paused debugger stalls agent `cdp` on that tab until the person resumes it.
- The page policy admits `devtools://devtools/bundled/` only for inspector surfaces, never for tabs or agent navigations.
- Host and daemon caps count inspectors separately (≤ 1 per tab).
