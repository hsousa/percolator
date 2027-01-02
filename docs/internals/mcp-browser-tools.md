# percolator-mcp browser tools: navigation, load waits, screenshots

Code: `packages/PercolatorCore/Sources/PercolatorMCPKit/Browser*.swift`. Invariants: that directory's `AGENTS.md`.

## Navigation (`BrowserNavigationTools.run`)

- navigate/back/forward/reload: mark the current page (`markScript`), send the daemon op (never resent), poll `pageStateScript` every 250 ms until a new document (`fresh`: no ref state since the mark) is `complete`, up to `loadTimeout` 15 s; the whole call races a watcher on `toolDeadline` 50 s (under the 60 s MCP client timeout) and ends with `deadlineLine`.
- `canGoBack/Forward` is an event-fed cache that can be stale right after a navigation: back/forward never refuse on it.
- Same-document navigation (hash, pushState) creates no new document and waits the full timeout; a complete page at the timeout answers with the unchanged note, one still loading is an error. Error-page behaviour unverified.
- No site gate (#1240, ADR 0039): a daemon refusal is a tool error with the daemon's text and code (`DaemonSession.toolError(for:)`), on the mark and during the polls alike (an older daemon's `approvalRequired`/`siteDenied` included).

## `browser_open` load wait (#1164)

- The call runs inside `toolDeadline` 50 s from its start. After `openBrowser` (and the reveal), polls `BrowserPage.state` on the injected clock up to `loadTimeout` or what the deadline leaves, raced against a watcher at the deadline that cancels a read still held and says it stopped waiting. Done when the state reads, `readyState` is `complete` and the URL is not `about:blank` (a new tab's first document). `fresh` is not asked: a reused tab already showing the page answers at once.
- Answer: `Opened browser:<id> <url>` + `BrowserPage.loadedText` lines. Still loading at the timeout, past the deadline, or a thrown refusal (takeover, daemon denial) -> the opened line + an advice line (`browser_wait_for` with load), never `isError`: the tab is open.
- Why: a `browser_screenshot` right after the open raced the load and the agent fell back to a headless browser.

## Errors that steer the agent (#1164)

- `BrowserTools.tabID` checks the tabs cache (welcome + `session.upserted` + `browser.tabState`) after parsing: absent -> "isn't open in this session anymore (closed?)" with `browser_list`/`browser_open` advice, nothing sent. The cache can lag only for a tab opened elsewhere moments ago; `openBrowser` already waits for its own tab to show.

## Failed media in `browser_snapshot` (#1740)

- The engine (official CEF build, no `proprietary_codecs`) plays no H.264, HEVC, AAC or HLS; no switch adds them. AV1, VP9, VP8, Opus, FLAC, MP3 and WAV play. An AV1 file with AAC sound plays with no error and no sound. `browser_open`'s description, the browser guide and the troubleshooting page say so: change all three if the engine gains the codecs (`RealBrowserHostTests.snapshotSaysWhichMediaFailedAndWhy` then fails).
- The script lists every `<video>`/`<audio>` of the document and its open shadow roots with a `MediaError`, or with `networkState` 3: when all `<source>` children fail the browser sets no `MediaError`. Hidden ones count (an `<audio>` without controls is never shown). Any error, not only codecs.
- Not seen: media in iframes, a detached `new Audio()`, a refused MSE `addSourceBuffer` (throws in the page, no element error).
- At most 50 lines, 2000 characters per address or message (`data:` addresses 80), then a count.

## Screenshots

- Viewport: `Page.captureScreenshot {format: png}` -> `ScreenshotFitter.fit` (long edge <= 2000 past 3 MiB). Reply "reply too large" -> one `{format: jpeg, quality: 80}` retry, sent as is when <= `ScreenshotFitter.maxBytes`.
- `full_page`: `Page.getLayoutMetrics` `cssContentSize` (width/height finite, >= 1, else a tool error with no capture), then the same captures with `captureBeyondViewport: true` and `clip {x: 0, y: 0, width, height, scale: 1}`, each side cut to `maxFullPageLength` 16384 device px over the device scale (`layoutViewport` / `cssLayoutViewport` client width, 1...4; unknown = 1) so a Retina page stays under Chromium's surface limit (the answer names the page size and the part shown).
