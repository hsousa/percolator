# Panels (daemon): discovery, trust, runner (ADR 0050)

Read `docs/internals/panels.md` Runner, Props, Refresh and Actions before changing discovery order, props, the folder hash, stdin/env, limits, rerun triggers, refresh timing, verbs, clicks or callbacks.

- `PanelService` is the ONE runner of panel programs; nothing else spawns them. One run per tab: a new one cancels the old (`generation`), an old result is never applied. A failed run keeps the last good tree.
- Trust: a `.project` panel runs only while `PanelFolderHash` of its folder equals `Project.trustedPanels[name]` (persistence-only, stripped from restored backups). Set only by `panel.trust` with the hash the person was shown (re-hashed at approval; mismatch `panelUntrusted`), never re-pinned by the daemon. `panel.trust`, `panel.act`, `panel.refresh` and `panel.setState` are tool-denied (not in `RequestHandler.allows`); never add them. Tools get only `panel.list|check|open|view` of their own session (#1426).
- The hash covers every entry (bytes, mode, symlink target, never followed); `.DS_Store` is the only skip. A new skip widens what runs unapproved: don't.
- Revoking a project's trust clears `trustedPanels` (`SessionManager.setProjectTrust`); a new revocation path must too.
- `run[0]` relative paths stay inside the folder (lexical check in `PanelRunner.command`); arguments are passed as written, never through a shell.
- Panel folders and `panel.json` are read without following symlinks (`PanelCatalog`); blocking reads go through `BlockingIO`.
- Limits: `PanelManifest.maxTimeout`, `PanelRunner.outputLimit`, `PanelFolderHash.maxEntries/maxBytes`. Never raise one to make a panel work.
- Background refresh (#1418): `PanelRefreshScheduler` only says when; `PanelService` runs. A background refresh never cancels a run in flight (`dirty`); every path that drops a tab's entry goes through `drop` (timer and path watch end). Timing takes the injected clock only.
- Props (#1486, ADR 0055): `PanelManifest.props(saved:own:)` is the ONE precedence rule; a saved value is judged at read (`PanelProp.value(nearest:)`), never at write.
- Settings (#1429, ADR 0058): `PanelOverrideSet.layers(for:in:)` is the ONE order: the project's User, its Shared (`PanelSettingLayers.inForce`: props only when approved), then the host's for a host/bundled panel; a project's own panel never reads the host's. Every read passes the project the panel runs in. Last runs are per `PanelScope`. `panel.catalog` lists one scope, never runs a program; last runs are memory only and `forget(project:)` drops a removed project's.
- Bare `RequestHandler`s (tests) have no `PanelService`: any name opens, nothing runs, `panel.list` is empty, `panel.trust`, `panel.act` and `panel.check` are `unsupported`.
- `panel.check` (#1426) runs through `PanelService.check` only: never an entry, view or verb; the trust gate is the tab run's; `stop()` ends checks in flight (`checks`); a read-only agent's non-`open`/`state` event is refused (`toolPanelCheckRefusal`).
- Pictures (#1427, ADR 0052): only `PanelRenderers` asks a client to draw; a `panel.render` goes to ONE connection, its answer is accepted only from it with its single-use token; a render never runs a verb, callback or `panel.act`; `panel.render.answer` stays tool-denied. A missing picture is `pictureProblem`, never a check error.
- Clicks (#1424): a verb runs only from a person's `panel.act` whose input the tab's last good tree carries (`PanelTreeCheck.carries`, else `panelActionGone`); a callback's `then` is never `callback`/`refresh`. `reloadDetail` (#1566) is no click: its `then` never runs. `agent.prompt`/`composer.insert` reach only `panelAgent(of:)` (`Session.defaultAgent`; a later pick is `panelAPI`-gated there). Callbacks run serially per tab, are never cancelled by another run (held triggers wait), and a click's `acts` entry never stays `running` past its answer.
- Capabilities (#1478): a verb with `needsCapability` runs only when the manifest of the run that drew the tree declares it (`permit`, clicks and `then` alike). A new verb decides `needsCapability` (anything reaching sessions, terminals, the agent or the web: true) and its `PanelCapabilityText` words. A bundled panel declares exactly the verbs its script uses (`BundledPanelsTests`).
- Bundled (#1433, ADR 0053): `BundledPanels` owns `<home>/bundled-panels` (mirrored from the shipped folder at start,
  anything else there removed). A new bundled panel = a folder in `packages/PercolatorCore/BundledPanels` (`panel.json`
  + script, `run: ["percolator-panels", "<x>.js"]`), never Swift; `BundledPanelsTests` runs every one. Bundled panels run
  as host panels: no approval, host-scope overrides. `percolator-panels` in `run[0]` is ONLY the runner beside the
  daemon (`PanelRunner.command`), never a PATH lookup.
- Customize (#1430): `PanelCopy` = the ONE copy of a panel folder (staged, renamed whole, never over an existing entry);
  `PanelCustomizer` alone writes `<home>/panel-origins`. Never put the origin in the copy, never delete a host panel (Trash
  only). `panel.customize|compare|keepCustomized|resetToBundled` are tool-denied. Read `docs/internals/panels.md` Customize
  before changing them.
- Schema (#1431): a new tree field or kind, verb or `panel.json` key needs its `PanelSchema` entry and a `PERCOLATOR_RECORD_SCHEMAS=1` run of `PanelSchemaTests` (the website's copies); the authoring guide (`website/.../guides/panels.md`) says it. Never hand-edit a schema file.
- Context state (#1479): `panel.json` `context` adds read-only fields to stdin only (never env, never a write path or token). A new field = a `PanelContextField` case with its refresh `Event`, a bound (`PanelContextState.max*` + `…Truncated`), its `PanelSchema` entry and guide text. A tab's `sessions` rerun is judged against what its OWN last run was given (`PanelSessionsGiven` in its entry), never a shared record; state is read after `setRefresh`.
