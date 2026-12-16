# Panels (daemon): discovery, trust, runner (ADR 0050)

Read `docs/internals/panels.md` Runner and Refresh before changing discovery order, the folder hash, stdin/env, limits, rerun triggers or refresh timing.

- `PanelService` is the ONE runner of panel programs; nothing else spawns them. One run per tab: a new one cancels the old (`generation`), an old result is never applied. A failed run keeps the last good tree.
- Trust: a `.project` panel runs only while `PanelFolderHash` of its folder equals `Project.trustedPanels[name]` (persistence-only, stripped from restored backups). Set only by `panel.trust` with the hash the person was shown (re-hashed at approval; mismatch `panelUntrusted`), never re-pinned by the daemon. `panel.trust` and `panel.act` are tool-denied (not in `RequestHandler.allows`); never add them.
- The hash covers every entry (bytes, mode, symlink target, never followed); `.DS_Store` is the only skip. A new skip widens what runs unapproved: don't.
- Revoking a project's trust clears `trustedPanels` (`SessionManager.setProjectTrust`); a new revocation path must too.
- `run[0]` relative paths stay inside the folder (lexical check in `PanelRunner.command`); arguments are passed as written, never through a shell.
- Panel folders and `panel.json` are read without following symlinks (`PanelCatalog`); blocking reads go through `BlockingIO`.
- Limits: `PanelManifest.maxTimeout`, `PanelRunner.outputLimit`, `PanelFolderHash.maxEntries/maxBytes`. Never raise one to make a panel work.
- Background refresh (#1418): `PanelRefreshScheduler` only says when; `PanelService` runs. A background refresh never cancels a run in flight (`dirty`); every path that drops a tab's entry goes through `drop` (timer and path watch end). Timing takes the injected clock only.
- Bare `RequestHandler`s (tests) have no `PanelService`: any name opens, nothing runs, `panel.trust` is `unsupported`.
