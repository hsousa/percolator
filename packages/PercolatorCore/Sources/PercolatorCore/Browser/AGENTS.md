# Browser (daemon side)

Host client (`BrowserHostClient`, `UnixSocketHostLauncher`), `BrowserMedia`, `BrowserService`. Host = `helpers/browser-host/` CEF app, started only by the daemon (host rules: `helpers/browser-host/AGENTS.md`).

## Invariants (every change)
- Mirrors to keep in sync with host C++: `BrowserHostInputTests.hostRowsMatch` = `units_tests.cc` `TestInputPolicy`; `HostMediaCodec` goldens = `media_tests.cc`; `HostMediaControl.isValid` ranges (`HostMediaCodec.bitrateRange` etc.) = host `args.h`/`media_channel.h`/`media_tests.cc`; other twins listed in the host AGENTS.md.
- No byte (token above all) goes to a host socket before `HostPeerCheck` passes on it (launch and media; #483). Production launchers keep `.spawnedHost`.
- Never use the default home from a daemon (reap would hit the real host). Terminate = SIGTERM host pid alone, group kill only after the wait; `BrowserHostClient.defaultKillAfter` (6 s) stays above the host's 5 s hard exit. Child env only `HOME`; `extraHostArguments` never pass sandbox-off/debugging/socket/token switches.
- `BrowserService.stop()` is required; `start()` after `notifier.start()`, `stop()` after `simulators.shutdownAll()`, media stopped first.
- Media lane `start` connects OFF `route` (an inline connect stalls the read loop). Sids never reused. `tabGone` is NOT tab closed (also fires for `tab.dropped` and an inspector's end).
- Live fields only via `StateStore.setBrowserLive`; "an agent drives this tab" = `driver` (#1679), never `agentActive` (acted last; for the takeover); viewer events are notices to local non-tool connections, never state.
- The person's hold (#1680, `BrowserTab.held`): every agent path that acts on a page goes through `perform`, `reads: true` only when it changes nothing the person sees. Never set or ended by a tool, a timeout or the host. Read `docs/internals/browser-daemon.md` Hold first.
- The agent's cursor (#1682, `+Pointer.swift`): only `perform(pointer:)` shows it; takeover, hold and closed-tab checks run before it shows AND after its wait. Never wait when no client draws the page.
- An agent's `browser.open` marks the tab (`markAgentOpened`): host tab created `.agent` by the viewer's first request, open and navigate share one gate (#873). A new path creating host tabs from an agent-supplied URL must do the same.
- No site approval (#1240, ADR 0039): never add a per-site gate, saved decision or prompt without a new ADR. `cdp` is agent-tools only and sends the host no `site`. Unverified local callers (#520, ADR 0007) are agent origin, never the person (a new browser request kind decides it in `handleBrowserLive`).
- Private hosts (ADR 0024) and local file pages (ADR 0022): host isolation / http(s)->`file://` block is never relaxed.
- Native prompt refusals answer `dismiss`, NEVER `allow:false`; a crashed host is never relaunched for a refusal/answer.
- Page notes (#1644, ADR 0069; service shared with simulators in `Notes/`) are the person's: never a tool's, never a takeover, removed only after their prompt was accepted. Page text reaches a prompt only through `PageNotesPrompt`/`PageText`. Read `docs/internals/browser-daemon.md` Page notes before changing them.
- Issue section (#1707, ADR 0073): only a click the host matched to a named person's input acts, on that person's connection alone; a new person-input path passes `connection:`, an agent's or unverified caller's never does. The page can read all it shows. Read `docs/internals/browser-daemon.md` Issue section before changing it.
- Sleeping tabs (#1666, ADR 0070): a new way to use a host tab counts as a use (`perform`, `touch`, `isShown`); any doubt keeps a tab awake; NO await between the last `candidate` and `forget(asleep:)`. Saved history and pictures are private: never logged, history never on the wire, pictures never on disk. Rules only in `BrowserSleepPolicy`. Keep Awake tabs never go to the host's `background` (#1667).
- Favicons: never a daemon-side fetch. `clearSiteData` never for a tool call.
- `PublicSuffixData.swift` (PercolatorProtocol) is GENERATED, never edit.
- `browserSites.list|revoke|answer` stay as 26.1-client shims until the protocol floor passes them; only `browserSites.clear` is live.
- Tests: rig launchers use a frozen `TestNow`, never short timeouts; `UnixSocketHostLauncherTests` share ONE fake script (`Rig.script`); `RealLaunchAgentTests` never touch `~/.percolator*`.

Read `docs/internals/browser-daemon.md` before changing: launcher (socket probe, token pipe, reaper, deadlines); `BrowserHostClient` states; media sessions; service control/takeover, native UI, agent CDP lanes, appearance, inspector folding, favicon; sleeping tabs; `browserSites.*` (26.1 shims), site clear, public suffix regeneration; `BrowserServiceTests`/`UnixSocketHostLauncherTests` rigs and the opt-in real-host / `RealLaunchAgent` suites.
