# percolator-mcp simulator tools

How `SimulatorTools` (`PercolatorMCPKit`) picks a device and what its answers add. Invariants: `packages/PercolatorCore/Sources/PercolatorMCPKit/AGENTS.md`; daemon ownership (registry, `simulator.ensure`): `packages/PercolatorCore/Sources/PercolatorCore/Simulators/AGENTS.md`, ADR 0027.

## Arguments

- `udid` `[A-Za-z0-9-]{1,64}`. Coordinates finite 0...1. `simulator_close` requires udid (a shutdown is never guessed).
- `simulator_open{type}` (#1104): trimmed, one line, <= `maxTypeLength` bytes, never with `udid`; isolation off -> error. Nothing is sent for a bad one. `type` = `simulator.ensure{type}` (xcslot names the private simulator per (label, type), creates and registers it when missing), then open. xcslot's unknown-type refusal names the valid types (`SimEnsure.unknownTypeMessage`): the tool passes it on.
- `simulator_fold`: exactly one of pose/angle, validated before device lookup.
- `simulator_rotate` (#1286): exactly one of orientation/direction, validated before device lookup; an orientation is one absolute daemon set. Answers the device orientation, plus the lit screen's picture turn when it differs (foldable).
- `simulator_keep` (#1306): `udid` optional (nil = the session's booted owned devices, resolved by the daemon; a named one is not checked locally: the daemon admits one its checkout owns or its tools used in the last 30 min), `minutes` clamped 1...120 locally (omitted = nil, daemon default 30); resent after a lost connection (a pin only extends).
- `simulator_erase` (#1286): udid required, and the list must show it as this session's (the daemon re-checks ownership); closes the device first, so a later refusal says it is now shut down. `simulator_recover`: the hint on every fused-worker error.

## Which device (#1017, #1256)

A session can own several simulators, one per device type (registered to its checkout). Host `xcslotSimIsolation` off: an omitted udid = the one Booted simulator machine-wide, else an error; no current simulator, no notes.

Isolation on, omitted udid (`resolve`):
1. The current simulator, while the list still shows it as this session's (else it is forgotten): Booted -> it; otherwise an error telling the agent to call `simulator_open` without udid.
2. Else the one Booted own simulator (it becomes current).
3. Several Booted own ones -> error listing their device lines (udid first); none -> error pointing to `simulator_open`.

`simulator_open` (`openTarget`): `type` -> ensure; `udid` -> it; else the current one (any state, booted by the open), else the one Booted own one (several -> the listing error), else `simulator.ensure` without type (the session's default type, reused when it exists).

Current simulator = per tool process (`ToolContext.currentSimulator`; `DaemonSession` memory, never on the wire: no `ProtocolVersion` bump). Set only after a successful `simulator_open` of an own device (ensured, current, booted own, or a named udid the list marks owned); its answer ends with `SimulatorTools.nowCurrent`. A new process (agent relaunch) starts without one and falls back to rule 2/3. `simulator_list` marks it `(this session, current)`.

## Shared note

A udid the agent names is looked up AFTER the call succeeded (one `simulator.list`, best effort: an unreadable list, isolation off or an unlisted udid adds nothing; a failing call answers its own error). Listed but not this session's -> the answer ends with a line break and `SimulatorTools.sharedNote` (use `type` for a device of this session's). A named own udid gets no note. Another session's device reads as shared too (the list carries only `ownedBySession`).

## Device reads

- Screenshot, ui tree, taps and swipes share one coordinate space (#1255, see AGENTS.md). Refusal exactly "no frontmost app" -> `noFrontmostApp` advice (a fresh device answers it ~15 s after Booted).
- `SimulatorGesture.perform` sends a best-effort `[up]` on any error/cancel.

## simulator_run (#1368)

- Sequenced in the tool (`SimulatorRunTool.swift`), never a daemon request: each step goes through the single-action `ToolContext` calls, so allowlist, holds, the input lane and resend rules are the other tools'. Every step is checked (strict per-action keys) before the device is resolved; a bad one = `step N: …`, nothing sent.
- Limits: <= 32 steps, 60 s per run (`runLimit`: checked before each step and caps a wait; a step already running is not cut), wait default 5 s, <= 30 s, polled every 250 ms on the injected clock (`BrowserPageTools.poll`). `type` with a target taps it, pauses `focusSettle` 1 s, types.
- Targets: label XOR id, optional role (exact) and index (0-based, tree order). Labels and ids match as the tree prints them (`RunTarget.same`: both through `SimulatorFormat.sanitized`, so whitespace/control/format runs are one space; a text past 120 characters also by its printed cut), case-sensitive. A fresh `uiTree` before each targeted step; several matches without index fail listing <= 10 candidates; a disabled element fails tap/type/swipe. `present`/`absent` count matches (several are fine; `absent` takes no index); `value` needs one element. A failed read inside a wait is "not yet" (the timeout names it).
- Answer: `Ran N steps` or `Step N of M failed`, a numbered line per step (`ok`, `failed: …`, `not run`), then the UI tree: the one the failing step read, else a fresh read (an action error, the end). Failure = `isError` with that text. `screenshot: true` appends an image; its failure is a line.
- Identifiers: the worker reads `accessibilityIdentifier` (protocol 190); a container with one is kept in the tree (a tap on it hits its middle).

## simulator_services (#1322)

- `keep`/`off`/`default`: arrays of ids (`[a-z.]`, <= 64 B, each id once across the three), checked locally; the daemon refuses unknown ids (`invalidRequest`, nothing written). No device argument: the session's checkout. A change writes the checkout's `.percolator.json` and is never resent (a lost answer = check with a plain `simulator_services`); a read resends.
- Answer: one line per service (`<id> on|off (<layer>, or entitlement: <key> in <file>) <name>: <effect>`, memory, drift), entitlement suggestions, what changed, then per private device when it applies.
- `requires` (#1365): app feature ids (`[a-z-]`, <= 64 B, each once), checked locally by shape only; the daemon owns the table (`SlotsSimServices.features`) and refuses an unknown id (`invalidRequest`, nothing written even with keep/off). The answer then leads with `<id>: yes (<name>)` or `<id>: no (<name>): pass keep [ids]`; a plain list adds one line naming every feature id with yes/no. Never writes by itself. Suggestions name their feature.

## DaemonSession

- `openSimulator`: boot unless Booted/Booting, poll every `bootPoll` 500 ms <= `bootWait` 45 s (under Codex's 60 s tool timeout, which ignores cancellation; an ensure before it spends from the same budget, `bootBudget`); `shutdownPolls` 2 consecutive Shutdown -> error; then (#1349, unless `new_tab`) `simulator.setTabDevice` of the tab `SimulatorTools.tabToSwitch` picks from the cache (none while a tab shows the udid; else the open tab on the current simulator, else the last open one), dropping this connection's hold on the device it showed (idle shutdown may take it; a later call re-attaches), best effort (a refusal = a new tab as before); then hold + `simulator.openTab`, and waits <= `tabWait` for the cache to show the tab on the udid (the next open's switch and `simulator_close` read it there). The answer names the replaced device.
- `closeSimulator`: detach, drop hold, shutdown. Then `simulator_close` (#1350, superseding #971) closes this session's tabs on the device, one `TabClose` per tab on the layout the previous close left, best effort: an unreadable session adds nothing, a failed close ends the answer with a note naming the tab left (never `isError`: the shutdown happened). A tab with the person's unsent notes stays, the answer says so (#1648). Only this tool closes tabs: idle/over-cap shutdowns and the person's Shut Down keep them (shut-down placeholder).
- Worst cases (no client-side timeout): `simulator_open` ~145 s (+ ~120 s when it ensures: lock 30 s, `simctl` 3 x 30 s), AX settings cold helper ~150 s, `simulator_fold` 41 s (`FoldOp.worstCase`) blocking the input lane.
