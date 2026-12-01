# percolator-mcp browser tools: navigation, load waits, screenshots

Code: `packages/PercolatorCore/Sources/PercolatorMCPKit/Browser*.swift`. Invariants: that directory's `AGENTS.md`.

## Navigation (`BrowserNavigationTools.run`)

- navigate/back/forward/reload: mark the current page (`markScript`), send the daemon op (never resent), poll `pageStateScript` every 250 ms until a new document (`fresh`: no ref state since the mark) is `complete`, up to `loadTimeout` 15 s; the whole call races a watcher on `toolDeadline` 50 s (under the 60 s MCP client timeout with `BrowserApprovals.defaultTimeout` 30 s for the one prompt the send may hold) and ends with `deadlineLine`.
- `canGoBack/Forward` is an event-fed cache that can be stale right after a navigation: back/forward never refuse on it.
- Same-document navigation (hash, pushState) creates no new document and waits the full timeout; a complete page at the timeout answers with the unchanged note, one still loading is an error. Error-page behaviour unverified.
- Site gate: daemon refusals `siteDenied`/`approvalRequired`/`invalidRequest` "Too many pending approvals…" become tool errors via `DaemonSession.toolError(for:)` (text = daemon message through `BrowserPage.safeLine`; sets `ToolError.gate`). A gate refusal on the mark = no mark (it is a cdp on the CURRENT page: the old site must neither block leaving nor be asked about); the new document is then told apart by an address differing from the tab cache's `oldURL`, so a same-address reload waits out the timeout. A gate refusal during the polls = the page redirected to a site not allowed: `redirectLine`, never an error.

## `browser_open` load wait (#1164)

- The call runs inside `toolDeadline` 50 s from its start (the open's own approval prompt counts). After `openBrowser` (and the reveal), polls `BrowserPage.state` on the injected clock up to `loadTimeout` or what the deadline leaves, raced against a watcher at the deadline: a state read is a daemon `cdp` that runs `authorizeAgent` on the tab's current site, so a redirect to an unapproved site can hold a second prompt; the watcher cancels it and the answer says it stopped waiting. Done when the state reads (the host's site check passed: the main frame committed the authorized site), `readyState` is `complete` and the URL is not `about:blank` (a new tab's first document). `fresh` is not asked: a reused tab already showing the page answers at once.
- Answer: `Opened browser:<id> <url>` + `BrowserPage.loadedText` lines. Still loading at the timeout, past the deadline, or a thrown refusal (takeover, daemon denial, site gate) -> the opened line + an advice line (`browser_wait_for` with load), never `isError`: the tab is open.
- Why: a `browser_screenshot` right after the open raced the load; the host refused it (`-32000 "page not on the authorized site"`) and the agent fell back to a headless browser.

## Errors that steer the agent (#1164)

- Host site refusal (`helpers/browser-host` `CdpSiteRefusal`, `docs/internals/browser-host.md`) arrives as `BrowserCdpResult.error`. `BrowserPage.refuseOffSite` turns it into "browser:<id> hasn't loaded page address <tab cache url> yet, or its page moved to another site: while it loads, browser_wait_for with load; if it moved, browser_navigate back to it." in `evaluate`, `input`, both screenshot captures and `getLayoutMetrics`. `state`/`check` (polls) keep treating it as "not yet".
- `BrowserTools.tabID` checks the tabs cache (welcome + `session.upserted` + `browser.tabState`) after parsing: absent -> "isn't open in this session anymore (closed?)" with `browser_list`/`browser_open` advice, nothing sent. The cache can lag only for a tab opened elsewhere moments ago; `openBrowser` already waits for its own tab to show.

## Screenshots

- Viewport: `Page.captureScreenshot {format: png}` -> `ScreenshotFitter.fit` (long edge <= 2000 past 3 MiB). Reply "reply too large" -> one `{format: jpeg, quality: 80}` retry, sent as is when <= `ScreenshotFitter.maxBytes`.
- `full_page`: `Page.getLayoutMetrics` `cssContentSize` (width/height finite, >= 1, else a tool error with no capture), then the same captures with `captureBeyondViewport: true` and `clip {x: 0, y: 0, width, height, scale: 1}`, each side cut to `maxFullPageLength` 16384 device px over the device scale (`layoutViewport` / `cssLayoutViewport` client width, 1...4; unknown = 1) so a Retina page stays under Chromium's surface limit (the answer names the page size and the part shown).
