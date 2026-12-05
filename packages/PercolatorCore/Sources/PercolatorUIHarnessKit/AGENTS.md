# PercolatorUIHarnessKit / percolator-ui-harness

Real `percolatord` fixtures for UI tests (iOS lane: `apps/ios/AGENTS.md`) and the website's demo scene. Deps: Protocol + Client only (`LayeringGuardTests`). Nothing here ships in the apps.

Read `docs/internals/ui-harness.md` before changing fixtures, the demo scene's seeding/providers/remote hosts, goose art, or marketing captures.

- Never write a fresh test executable (`fake-claude`, `fake-codex` are checked in, run from the source tree).
- Agents run with the person's login `HOME`, never the fixture's.
- `fixtures/demo-world.json` (`DemoWorld`) = THE one definition of the demo world; everything is generated from it (`DemoFiles`, `DemoTurns`); never hard-code world text in Swift. `PercolatorDemo` (iOS) bundles a byte copy (`PercolatorClient/Sources/PercolatorDemo/Resources/demo-world.json`): change the file, copy it there, run `DemoWorldTests` (Core and Client)/`DemoSceneTests`.
- A new real resource the demo creates must be torn down in `DemoRuntime.stop`.
- Demo world edits keep `DemoWorld.problem` passing and the naming rules (sessions read like namer output, never the project's name; internals). Provider plan/catalog/usage reach the daemon only through real paths (turns, `DemoProviders` answers served by the fake CLIs).
- `percolator-ui-harness` is copied beside the Debug app (`BUILT_PRODUCTS_DIR`), never inside it. Simulator routes take a canonical udid, never `booted`. Never preload `hosts.json` for remote hosts (pair through Add Host).
- The goose = `GooseArt` only; never hand-draw it elsewhere.
