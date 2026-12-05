# UI harness internals

Detail for `packages/PercolatorCore/Sources/PercolatorUIHarnessKit/AGENTS.md`.

## Fixtures
- `FixtureSpec` -> `POST /daemons` (`HarnessRouter` doc lists every route). Fake simulator (`FixtureSimulator`), stub or recorded `claude` (`fake-claude`, checked in, run from the source tree: Gatekeeper scans each new executable once).
- `FixtureSpec.child` (#1270): spawned through the root agent's `session.spawn` like the demo's children (config `sessions.planApproval: allow` only then), needs `fakeClaudeTurn`.
- Agents run with the person's login `HOME`; `fake-claude` finds fixture files from its working directory (the session's checkout), never `$HOME`.

## Demo world
- `DemoWorld.problem` guards what seeding relies on: prompts matched as substrings of the daemon's JSON line (no `"`, `\`, `/`, control chars); first session = the project's root; a child names an earlier top-level session with a turn; every reference names a session.
- Names (#1198): Title Case like the namer's output, <=30 chars (sidebar row); worktree branch = kebab slug of the name, unique (`Session.branch`); 1-4 sessions per project, never the project's name.
- `providers.claude|codex` (#1213: plan, catalog, usage = utilization + `resetsInMinutes`; Claude's `model` must be a catalog value/`resolvedModel` so the status bar shows its display name) reach the daemon only through real paths: turns' init `model` + `rate_limit_event` (`DemoTurns`), and `DemoProviders` answers in `<home>/demo-providers/` served by `fake-claude` (`initialize`, `get_usage`; before the prompt only in the demo) and checked-in `fake-codex` (`app-server` JSON-RPC: `model/list`, `account/read`, `account/rateLimits/read`) to the startup catalog probe. Only the demo daemon runs probes (`catalogProbes`) and gets its config before `start` (`prepareDemo`). iOS `PercolatorDemo` sends the same catalogs/usage in its welcome and `effective.model` on every agent.
- Run: `percolator-ui-harness demo --daemon <percolatord> [--no-simulator] [--no-browser]` (or `POST /daemons/demo`); prints `DemoSceneInfo` + the Mac app launch (`PERCOLATOR_HOME=<home> ... -SkipDaemonRegistration`); SIGTERM/SIGINT tears down.
- Real parts: real `simctl`/sim worker (`FixtureDaemon.useRealSimulator`); harness compiles Goose Alarm (`swiftc`, SDK major `.0` target), creates its OWN device, deletes it on stop (`DemoRuntime.stop`). Remote hosts (#1195) = one more fixture daemon each (config `host.name`, nothing seeded), started LAST (invitations last 5 min), links in `DemoSceneInfo.remotes`; `MarketingCaptureUITests` pairs them via Add Host (under `-UITesting` secrets are in memory: never preload `hosts.json`).
- Goose (#1208): `GooseArt` = five poses as SVG path data (absolute M/L/C/Z, `GooseShape`) on a 100-pt grid; app `Goose.swift`, diff picture and app icon are generated from it. Changing art: render every pose at 28-250 px, light and dark, before committing.
- Tests run with simulator and browser off; those two are checked by hand.
- Marketing captures (#1185, `scripts/capture-marketing.sh`): Debug Mac app build copies `percolator-ui-harness` to `BUILT_PRODUCTS_DIR` (beside the app, never inside: `embed-daemon.sh`) so `MarketingCaptureUITests` boots the scene inside the VM. `POST /simulators/<udid>/look` (`SimulatorLook`: 9:41 status bar + appearance via `/usr/bin/xcrun simctl`; canonical udid only, never `booted`) and `POST /simulators/<udid>/push` (`SimulatorPush`, #1214: plain `aps` alert + the app's category, no `mutable-content`) serve the iPhone suite, which can't run simctl.
