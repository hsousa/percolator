# PercolatorMCPKit / percolator-mcp

MCP server (stdio) for an agent's session: browser tabs, workspace layout, this Mac's simulators, checkout disk, host conversation history, panels, the merge queue. Executable `Sources/percolator-mcp/main.swift` (thin). Deps: Protocol + Client only (`LayeringGuardTests.coreToolTargets`; Core's tests may import the kit). No third-party deps (ImageIO/CoreGraphics only in `ScreenshotFitter`).

Read `docs/internals/mcp.md` before changing server env/JSON-RPC, any `session_*`/`workspace_*`/disk/history/editor tool, batches (`TabClose`/`TabMove`), or `DaemonSession` (resend, caches, simulator holds). `docs/internals/mcp-browser-tools.md` before navigation, `browser_open` load wait, screenshots. `docs/internals/mcp-simulator-tools.md` before simulator targeting/answers.

New MCP tool needs: entry in its `*Tools` enum + `ToolRegistry` (unique names); strict `Arguments` (object or null, unknown names refused, `null` = omitted, bad -> `isError`, nothing sent); `ToolContext` method + `DaemonSession` impl choosing `resend`; update `MCPServerTests.browserToolNames`/`WorkspaceToolsTests.workspaceToolNames`/`DiskToolsTests.diskToolNames`/`HistoryToolsTests.historyToolNames`/`PanelToolsTests.panelToolNames`/`MergeQueueToolsTests`, tool counts, `McpServerLaunch` hints (Core); a `PercolatorTool` case (Protocol; the compiler then asks `PercolatorUI/Agent/PercolatorTools` for transcript title + approval words; new/retyped argument goes in `PercolatorApproval.fields`); tests in `Tests/PercolatorCoreTests/MCP/` with `FakeToolContext`. A daemon request must pass `ToolScope.admits` (Core) + wire bump in Protocol.

## Invariants

- Env `PERCOLATOR_MCP_SOCKET`, `_TOKEN`, `_SESSION`, optional `_AGENT` set per launch by the daemon (`McpServerSetup`). Missing -> `UnavailableContext`: every call `isError` naming the variable.
- stdout = JSON-RPC only; logs stderr. Tool failures are `isError` results, never JSON-RPC errors. Concurrency <= `maxInFlight` 16. Result line budget 8 MiB.
- Page/simulator/history text is untrusted: `BrowserPage.untrustedLine` / "untrusted text" notices, `sanitized`/`safeLine` (control/format/separators -> space, length caps, escaped quotes); page-controlled strings only quoted after a fixed phrase. History entry text lines indented four spaces (tool lines two) so past text can't forge entries.
- Simulators: never another session's by default; current simulator = per tool process (`ToolContext.currentSimulator`, memory only, never on the wire), set only by `simulator_open` of an own device. One simulator tab per session (#1349): `simulator_open` switches it unless `new_tab`; `simulator_close` closes the device's tabs (#1350), no other shutdown does. Coordinates finite 0...1; `simulator_close` and `simulator_erase` require udid; erase only an own device (`ownedBySession`, daemon re-checks). Screenshot, UI tree, taps and swipes share ONE space: the lit screen as clients show it (#1255). `simulator_run` (#1368) only sequences the single-action `ToolContext` calls: never its own daemon request or resend rule.
- ONE tab reference format (`WorkspaceTab`): `diff`, `files`, `settings`, `<agent|tasks|terminal|browser|simulator|preview|panel>:<local>` (or `:<host>:<local>`); open tools print them; malformed/other host/not in cached layout -> error, nothing sent. Local refusals mirror `RequestHandler.toolMayApply`; the daemon still decides.
- Resend: never resend `agent_create`, `agent_close`, `session_create`, `session_plan`, `session_send`, `session_archive`, `merge_queue_submit`, `merge_queue_remove`, real `disk_prune`, `project_setup_test`, `project_request`, `terminal.open`, input-like calls (CDP input, navigation, history, simulator touch/text/button/fold/rotate/recover/erase/app; `resend: false`). Reads, `session_stop`, `session_rename`, `session_report`, `session_compact`, `session_list`, `project_settings` (sets/unsets are idempotent), `project_setup_files` resend. A lost-input error names the call and says check with snapshot/screenshot.
- `session_report`: description + `McpServerLaunch.reportHint` (own paragraph, last) say finished work ends with a report (`SessionReportToolTests` pins "call `session_report` as your last step"; Codex reads only the description); not in `MCPServer.instructions` (read twice). `reportUnconfirmed` (`SessionReportAnswer.unconfirmed`) = plain text "Not reported yet: ...", never `isError`.
- Descriptions: `session_rename` only on the person's request; `session_send` says its message arrives as work the person delegated through the sender (ADR 0043), never as the person's own words; `session_create`: separate work only, the person decides, plan first.
- `session_create`: omitted provider/model = host default, NOT the parent's; a child never shares the caller's worktree (standalone work only); parent asks for what it wants back in `completion`, not a later message.
- `session_archive`: `removeWorktree: true, force: false`; `branchUnmerged`/`workspaceDirty` -> second archive `removeWorktree: false`, answer says why. Daemon admits stop/archive only for own attached children, `agent_close` only for agents the calling agent added.
- Disk: `disposablePaths` nil -> "unknown", never "nothing to delete". Every tool is pre-allowed (ADR 0042): a tool needing the person asks through the daemon; `editor_selection` has no consent prompt.
- Tab open: `SessionLayout.openingRegion` decides; `browser_open`/`kind: file`/`panel_open` drop a named region while tabs of that kind are open (`region(forAgentOpening:)`); tasks = own `agentID` only. `reveal` failing after a successful open = note, never `isError`.
- `kind: file` = `preview.open`; a tool's own call touches its path (`FileService.previewPath(touchedByCaller:)`; Core `touchedPaths` matches `McpServerLaunch.openedFile`, pinned to `workspace_open`; `editor_select` counts too).
- `ScreenshotFitter.fit` (shared by `browser_screenshot`): PNG > 3 MiB (`maxBytes`) -> long edge <= 2000, <= 4 shrink tries; `hardLimit` (8 MiB - 4 KiB) * 3/4. "reply too large" (`isReplyTooLarge`) -> ONE JPEG q80 retry; other errors never retried. `full_page` clips each side <= `maxFullPageLength` device px.

## Browser page tools

- A page script passes `reads: true` only when it changes nothing the person sees (no scroll, focus, selection): the daemon runs those while the person holds the tab, and refuses any other (#1680).
- A call that clicks or scrolls passes `pointer` (from the script's `at`, a fraction of the visible page, never pixels). An answer that `waited` (#1682): look the element up again before pressing.
- Refs `^e\d{1,11}$`: `window.__percolatorAgent` is forgeable by a hostile page; nonce/bounds guard accidents only.
- `browser_click` on iframe/frame/embed/object (`frameTags`), or under one -> error, NO press. Input events never resent; an error between events aborts with no compensating release.
- `browser_snapshot` caps (`maxSnapshotLines` 600, 20000 nodes, depth 200): names via bounded subtree walk (`textOf`), never innerText/textContent of subtrees. Secrets print `value=(hidden)` (`isSecret`): `type=password` or `autocomplete` token in `secretTokens`; a new secret kind goes there. Failed media (`mediaLines`) goes above the page lines, outside those caps.
- Polling (`wait_for`, load waits, `loadTimeout` 15 s): injected clock (`make(clock:...)`, `makeOpen(clock:)`), poll count AND clock deadline.
- `browser_open` `url` XOR `path` (daemon resolves to `file://`); local HTML never goes to the file preview (shows source). `browser_reload` over open-new/close-old (churn collapsed the side region).
- Back/forward never refuse. No site gate (ADR 0039): no text tells the agent to approve a site; daemon refusal = tool error verbatim. `browser_open` never fails after the tab opened (unloaded/refused = advice line).
- Scripts tested in JavaScriptCore against a DOM stub (`BrowserPageScriptTests`); extend the stub, never string-match scripts.

## DaemonSession

- Session cache and tabs cache = welcome's own session + seq-ordered `session.upserted` ONLY (tabs also `browser.tabState`); answers never write it. Calls answered with a session wait <= `tabWait` 2 s for the cache to show the layout.
- Simulator holds: `holds[udid]` cleared on new connection; `simulatorNotAttached` (match the code) -> re-attach + retry once, only a gesture's first batch. Touch/text/button/fold/rotate/recover/gestures on one FIFO lane (`serially`).
- No client-side request timeout; cancellation -> `CancellationError`.

## Tests

`Tests/PercolatorCoreTests/MCP/`: `MCPServerTests` (`FakeToolContext`/`MCPHarness`), `*EndToEndTests` (real `Daemon`), `BrowserCdpSessionTests`, `BrowserToolsTests`, `DaemonSessionCacheTests`. A fault transport that forwards the failing frame must drop everything received after (`BrowserToolsTests.LossyFrames`, `lose()` before the send) and fail the send only once that answer was dropped (`droppedAnswers`). Live opt-in: `Simulators/RealSimulatorAgentToolsTests`.

Packaging: `Contents/Helpers` next to `percolatord` (`embed-daemon.sh` `executables`, `release.sh` `helpers`, `test-release.sh`).
