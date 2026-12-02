# PercolatorUIHarnessKit / percolator-ui-harness

Real `percolatord` fixtures for UI tests (iOS lane: `apps/ios/AGENTS.md`) and the website's demo scene. Deps: Protocol + Client only (`LayeringGuardTests`). Nothing here ships in the apps.

## Fixtures

- `FixtureSpec` -> `POST /daemons` (`HarnessRouter` doc lists every route). Fake simulator (`FixtureSimulator`), stub or recorded `claude` (`fake-claude`, checked in, run from the source tree: Gatekeeper scans each new executable once, never write a fresh one).
- Agents run with the person's login `HOME`, never the fixture's: `fake-claude` finds fixture files from its working directory (the session's checkout, under the fixture home), never `$HOME`.

## Demo scene (#1182)

- `fixtures/demo-world.json` (`DemoWorld`) = THE one definition of the demo world: groups, projects, tints, sessions, turns, hosts, build queue, diff, Goose Alarm and Plant Therapist text. The harness generates everything from it (`DemoFiles`, `DemoTurns`); never hard-code world text in Swift. `PercolatorDemo` (iOS) bundles a byte copy (`PercolatorClient/Sources/PercolatorDemo/Resources/demo-world.json`, #1183). Change the world in the file, copy it there, then `DemoWorldTests` (Core and Client)/`DemoSceneTests`.
- `DemoWorld.problem` guards what seeding relies on: prompts are matched as substrings of the daemon's JSON line (no `"`, `\`, `/`, control characters); the first session is the project's root (any name, like a real root session the namer titled); a child names an earlier top-level session with a turn; every reference names a session.
- Names (#1198): sessions read like the namer's output (Title Case titles like "Raise the Honk Limit to 11", ≤30 chars to fit the sidebar row; a worktree's branch = the kebab slug of its name, unique (`Session.branch`)), 1-4 per project, never the project's name; keep that when adding one. `usage` (fiveHour, sevenDay: utilization + `resetsInMinutes` from seeding) rides every turn as a `rate_limit_event` (`DemoTurns`), the path real usage takes: only the fake `claude`'s provider, so one account's bars; the iOS demo ignores it.
- Run: `percolator-ui-harness demo --daemon <percolatord> [--no-simulator] [--no-browser]` (or `POST /daemons/demo`); prints `DemoSceneInfo` + the Mac app launch (`PERCOLATOR_HOME=<home> … -SkipDaemonRegistration`); SIGTERM/SIGINT tears down.
- Real parts: the daemon runs the real `simctl`/sim worker (`FixtureDaemon.useRealSimulator`); the harness compiles Goose Alarm (`swiftc`, SDK major `.0` target), creates its OWN device and deletes it on stop (`DemoRuntime.stop`): a new real resource must be torn down there too. Child sessions go through a real `session.spawn` on the parent agent's tool token (config `sessions.planApproval: allow`). Remote hosts are fake `hosts.json` entries on `.invalid` routes.
- The goose (#1208) = `GooseArt` only: five poses as SVG path data (absolute M/L/C/Z, `GooseShape`) on a 100-pt grid; the app's `Goose.swift`, the diff picture and the app icon are generated from it, never hand-drawn elsewhere. Changing the art: render every pose at 28-250 px, light and dark, before committing.
- Tests run with simulator and browser off (no Xcode, no CEF host); those two are checked by hand.
- Marketing captures (#1185, `scripts/capture-marketing.sh`): the Debug Mac app build copies `percolator-ui-harness` to `BUILT_PRODUCTS_DIR` (beside the app, never inside: `embed-daemon.sh`) so `MarketingCaptureUITests` boots the scene inside the VM (only products ship there). `POST /simulators/<udid>/look` (`SimulatorLook`: 9:41 status bar + appearance via `/usr/bin/xcrun simctl`; canonical udid only, never `booted`) serves the iPhone suite, which can't run simctl.
