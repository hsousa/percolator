# Browser (daemon side)

Host client (`BrowserHostClient`, `UnixSocketHostLauncher`), `BrowserMedia`, `BrowserService`, site approval (`BrowserApprovals`, `BrowserGrantStore`). Host = `helpers/browser-host/` CEF app, started only by the daemon (host rules: `helpers/browser-host/AGENTS.md`).

## Invariants (every change)
- Mirrors to keep in sync with host C++: `BrowserHostInputTests.hostRowsMatch` = `units_tests.cc` `TestInputPolicy`; `HostMediaCodec` goldens = `media_tests.cc`; `HostMediaControl.isValid` ranges (`HostMediaCodec.bitrateRange` etc.) = host `args.h`/`media_channel.h`/`media_tests.cc`; other twins listed in the host AGENTS.md Layout.
- No byte (token above all) goes to a host socket before `HostPeerCheck` passes on it (launch and media; #483). Production launchers keep `.spawnedHost`.
- Never use the default home from a daemon (reap would hit the real host). Terminate = SIGTERM host pid alone, group kill only after the wait; `BrowserHostClient.defaultKillAfter` (6 s) stays above the host's 5 s hard exit. Child env only `HOME`; `extraHostArguments` never pass sandbox-off/debugging/socket/token switches.
- `BrowserService.stop()` is required (follow tasks hold it strongly); `start()` after `notifier.start()`, `stop()` after `simulators.shutdownAll()`, media stopped first.
- Media lane `start` connects OFF `route` (an inline connect stalls the connection's read loop). Sids never reused. `tabGone` is NOT tab closed (also fires for `tab.dropped` and an inspector's end, #418).
- Live fields only via `StateStore.setBrowserLive`; viewer events are notices to local non-tool connections, never state.
- `cdp` is agent-tools only; `.person` never gates; unverified local callers (#520, ADR 0007) are agent origin, never the person (a new browser request kind decides its unverified behaviour in `handleBrowserLive`); agent op gate order `liveTab` -> `authorizeAgent` -> CDP lane -> `perform`; a prompt wait never holds a lane.
- Native prompt refusals answer `dismiss`, NEVER `allow:false`; a crashed host is never relaunched for a refusal/answer.
- Unverified callers' approvals (#547): their prompts name them (`asker`), never merge with the agent's, have their own cap; answers are their connection's alone, never written to `BrowserGrantStore`, never read from the agent's allows/allow-once (a project deny binds them). A new gated op passes `caller` through.
- Approvals: no suspension between the last lookup and waiter registration; every `requested` gets exactly one `resolved`; outcome never handed out before the grant write. `BrowserGrantStore` never writes a file it couldn't read (`leaveAlone`).
- Favicons: never a daemon-side fetch. `clearSiteData` never for a tool call.
- `PublicSuffixData.swift` (PercolatorProtocol) is GENERATED, never edit: `python3 -I scripts/gen-public-suffix.py <public_suffix_list.dat>` (ICANN+PRIVATE); regenerate on CEF bumps or yearly.

## Read `docs/internals/browser-daemon.md` before changing
Launcher (socket probe, token pipe, reaper, deadlines); `BrowserHostClient` states (restart, fuse, idle, replay, stale build); media sessions (attach, lane, pacing, host restart/park); service control/takeover, native UI, agent CDP lanes, appearance, inspector folding, favicon; site approval store/prompts/wiring, `browserSites.*`, site clear.

## Tests
- `BrowserServiceTests` (+ extensions, Inspector): gate in-flight ops with `fake.hang(op)` + `rig.answer(op)`; after `fake.crash()` wait for `client.status == .restarting` before the next request. `UnixSocketHostLauncherTests`: shell-script `Fake.app`, ONE script for every rig (`Rig.script`, a symlink to the shared master via `FakeExecutable.installSymlink`, #460, #507: a hard link failed with EPERM; `ownExecutable` before a chmod/touch/bundle copy; per-rig `prelude`/`body` files under `$OUT`, found from `$0`), scripts wait on a file not `sleep`; waits on tasks/processes go through `untilCancelled` (a host that never runs fails one test at its limit). Every rig launcher's `now` is a frozen `TestNow` (never short timeouts): a deadline passes only on `jump`. Waits use `waitFor`. Approval tests need `Rig.announced(n)` as barrier (`waitForSleepers` is none).

## Real-host tests (opt-in, GUI session)
- `PERCOLATOR_REAL_BROWSER_HOST=1 scripts/test.sh PercolatorCore --filter RealBrowserHost` (needs the app built by `scripts/browser-host/build.sh`). Suites nested in `RealBrowserHostTests` share its `.serialized` (one host at a time): `RealBrowserHostLaunchTests` (#339), `RealBrowserMediaTests`, `RealBrowserAgentToolsTests`. Process scope = this run only (match argv[0] under tested app path or run socket path; "contains app path" also matches the launching shell). `PERCOLATOR_REAL_BROWSER_HOST_LOG=1` prints host logs.
- `RealLaunchAgentTests` (`PERCOLATOR_REAL_LAUNCHAGENT=1 ... --filter RealLaunchAgent`; needs built `percolatord` in `PERCOLATOR_DAEMON_PRODUCTS`, default `.build/debug`): daemon as throwaway LaunchAgent `dev.percolator.test.launchagent.<uuid8>` under `/tmp/pla-<uuid8>`, never `~/.percolator*`. Signature error `-67030` is benign (≤ `benignHostBound` 5 host-pid lines). Host must be a direct child of the daemon, daemon its responsible process. BTM comparison only with `PERCOLATOR_REAL_LAUNCHAGENT_BTM=1` (admin dialog).
