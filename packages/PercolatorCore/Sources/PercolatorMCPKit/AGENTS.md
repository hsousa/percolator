# PercolatorMCPKit / percolator-mcp (#258, #291)

MCP server (stdio) an agent runs to reach its own session's browser tabs and this Mac's simulators. Executable `Sources/percolator-mcp/main.swift` (thin), logic here. Deps: Protocol + Client only, never Core/Slots (`LayeringGuardTests.coreToolTargets`; Core's tests may import the kit). No third-party deps (ImageIO/CoreGraphics only in `ScreenshotFitter`).

Recipe, new MCP tool: add to `BrowserTools`/`SimulatorTools`/`BrowserPageTools`/`BrowserNavigationTools` + `ToolRegistry` (names unique, `precondition`); strict `Arguments` (object or null, unknown names refused, `null` = omitted, bad -> `isError`, nothing sent); a `ToolContext` method + `DaemonSession` impl choosing `resend`; update `MCPServerTests.browserToolNames`, tool counts; tests in `Tests/PercolatorCoreTests/MCP/` with `FakeToolContext`. Needs a daemon request: it must pass `ToolScope.admits` (Core) and wire bump in Protocol.

## Server

- Env `PERCOLATOR_MCP_SOCKET`, `_TOKEN`, `_SESSION` (`host:local`), set per agent launch by the daemon (`McpServerSetup`, `../PercolatorCore/Agents/AGENTS.md`). Missing -> `UnavailableContext`: process starts, every call `isError` naming the variable.
- stdout = JSON-RPC only (one line per answer); logs stderr; SIGPIPE ignored. `LineSplitter`: line > 8 MiB -> `-32700`. EOF -> answer what was read, exit 0.
- `MCPServer`: JSON-RPC 2.0 newline-delimited. `initialize` echoes client `protocolVersion` if in `supportedProtocolVersions` else newest; `tools.listChanged` false; notifications never answered. Errors: malformed JSON `-32700`; invalid request `-32600`; unknown method `-32601`; `tools/call` bad/unknown name `-32602`. Tool failures are `isError` results, never JSON-RPC errors. Concurrency <= `maxInFlight` 16.
- `ToolResult.images` -> image content parts after the one text part. Result line budget 8 MiB (= browser host CDP reply cap).
- Page/screen text from pages or simulators is untrusted: always `BrowserPage.untrustedLine` / "untrusted text" notices, `sanitized`/`safeLine` (control/format/separators -> space, length caps, escaped quotes). Page-controlled strings are only ever quoted after a fixed phrase.
- Simulator tools: `udid` `[A-Za-z0-9-]{1,64}`; omitted -> exactly one Booted simulator else error naming `simulator_list`. `simulator_close` requires udid (never guess a shutdown). Coordinates finite 0...1. `simulator_fold`: exactly one of pose/angle, validated before any device lookup. `simulator_ui_tree` reads the cover display (AX display 0): inner screen via `simulator_screenshot`. Refusal exactly "no frontmost app" -> `noFrontmostApp` advice (fresh device answers it ~15 s after Booted). Swipe: `SimulatorGesture.perform` sends best-effort `[up]` on any error/cancel.
- `ScreenshotFitter.fit` (shared by `browser_screenshot`): PNG > 3 MiB (`maxBytes`; Claude API images <= 5 MB) -> long edge <= 2000, shrunk <= 4 tries; undecodable -> original; `hardLimit` ((8 MiB - 4 KiB) * 3/4).

## Browser page tools (#318)

- Refs: `window.__percolatorAgent` lives in the page's own JS world; a hostile page can forge it. Nonce/bounds guard against accidents only (stale refs after navigation, huge pages), by design; isolated worlds out of scope. Refs `^e\d{1,11}$`.
- `browser_click`: covered by iframe/frame/embed/object (`frameTags`, clickjacking) -> error, NO mouse event. Input events are never resent; an error between events aborts with no compensating release (button may stay down; said in the description).
- `browser_snapshot` caps (`maxSnapshotLines` 600, 20000 nodes, depth 200) bound hostile pages: keep names read via bounded subtree walk (`textOf`), never innerText/textContent of whole subtrees.
- Polling (`wait_for`, navigation load wait, `loadTimeout` 15 s): injected clock (`make(clock:...)`), poll count AND clock deadline; thrown tool error (takeover) ends the wait.
- Navigation: ops marked with `markScript` first; `canGoBack/Forward` cache may be stale so back/forward never refuse. Site gate (#321): daemon refusals `siteDenied`/`approvalRequired`/`invalidRequest` "Too many pending approvals…" become tool errors via `DaemonSession.toolError(for:)` (all three refusal sites; text = daemon message through `BrowserPage.safeLine`, site name only; sets `ToolError.gate`). A gate refusal on the `markScript` = no mark (the mark is a cdp on the CURRENT page: the old site must neither block leaving it nor be asked about); the new document is then told apart by an address differing from the tab cache's `oldURL`, so a same-address reload waits out the timeout. One tool call holds at most one prompt. Same-document navigation waits the full timeout; error-page behavior unverified.
- Screenshot: a PNG reply "reply too large" (`isReplyTooLarge`) is retried ONCE as JPEG q80; other errors never retried.
- Scripts are tested in JavaScriptCore against a DOM stub (`BrowserPageScriptTests`); extend the stub, never string-match scripts.

## DaemonSession

- Lazy connect (`.tool` kind), one shared connect at a time; transport error -> reconnect + resend once, except input-like calls (`resend: false`: CDP input, navigation, history, simulator touch/text/button/fold/app): lost-input error names the call and says check with snapshot/screenshot. Connect errors: `versionMismatch` -> "daemon version mismatch", hello refused -> "token rejected", else "daemon unreachable at <path>". Resent `browser_close` on a gone tab = success.
- Tabs cache = welcome's own session + `session.upserted` + `browser.tabState`. `openBrowser` waits <= `tabWait` 2 s for the tab to appear.
- Simulators: `holds[udid]` = last input seq, cleared on new connection (seq restarts at 1; daemon keys by (connection, session, udid)). `sendHeld` attaches lazily; `simulatorNotAttached` (match the code, never the text) -> re-attach + retry once; other refusals are the tool error. Touch/text/button/fold and whole gestures run on one FIFO lane (`serially`); `simulatorGesture` holds the lane across all batches/sleeps. Only a gesture's first batch may re-attach; later lost hold stops the gesture. Screenshot needs no hold.
- `openSimulator`: boot unless Booted/Booting, poll every `bootPoll` 500 ms <= `bootWait` 45 s (under Codex's 60 s tool timeout, which ignores cancellation); `shutdownPolls` 2 consecutive Shutdown -> error; then hold + `simulator.openTab`. `closeSimulator`: detach, drop hold, shutdown; tab untouched.
- No client-side request timeout: daemon budgets bound calls. Worst cases: `simulator_open` ~145 s, AX settings on cold helper ~150 s, `simulator_fold` up to 41 s (`FoldOp.worstCase`) blocking the input lane. A timed-out call may still finish daemon-side; repeating is idempotent. Cancellation -> `CancellationError`.
- Test seams: `init(sessionID:tabWait:bootWait:bootPoll:connector:)`, `heldSimulators()`, `queuedInputCount()`, `dropConnection()`.

## Tests

`Tests/PercolatorCoreTests/MCP/`: `MCPServerTests` (`FakeToolContext`/`MCPHarness`), `SimulatorToolsTests`, `SimulatorToolsEndToEndTests` (real `Daemon` + fake simctl + `StubWorker`), `BrowserPage*Tests`, `BrowserNavigationToolsTests`, `BrowserCdpSessionTests` (`ToolConnectionTests.rig(browserHost:)`), `BrowserToolsTests` (built executable via `PTYSpawnHelper.candidateDirectories()`). Live opt-in: `Simulators/RealSimulatorAgentToolsTests` (`../PercolatorCore/Simulators/AGENTS.md`).

Packaging: ships in `Contents/Helpers` next to `percolatord` (`apps/mac/Scripts/embed-daemon.sh` `executables`, `scripts/release.sh` `helpers` list, `scripts/tests/test-release.sh`).
