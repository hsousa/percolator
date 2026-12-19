# PercolatorPanelsKit / percolator-panels

The JavaScript panel runner (ADR 0053, #1433): `percolator-panels <script.js>` runs the script's `render(input)` on
JavaScriptCore with the panel's stdin and prints one view tree. Executable `Sources/percolator-panels/main.swift`
(thin). Apple frameworks only (`LayeringGuardTests.panelsTargets`); Core's tests import the kit. Read
`docs/internals/panels.md` Runner before changing the host API, exit statuses or limits.

- A panel program, not the daemon: it never reaches the daemon and runs no verb. Every action is data in the tree.
- The host API (`percolator.run/runAll`, `percolator.cache`, `console`) is a contract under `panelAPI`: additive only;
  a new function needs the ADR's bar (every panel would need it), its prelude check, `PanelScriptTests` and the
  authoring guide's runner section. No timers, network or file APIs: panels reach out through commands.
- Commands are argument lists (`ScriptCommand`), never a shell line, `posix_spawn`ed into the runner's process group
  (never Foundation `Process`: its children lead their own groups and outlive the daemon's kill).
- Cache files are plain names inside `PERCOLATOR_PANEL_CACHE` only (`PanelScript.file`); never a path.
- Bundled panels' scripts live in `packages/PercolatorCore/BundledPanels`, not here.
