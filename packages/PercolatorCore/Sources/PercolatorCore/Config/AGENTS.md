# Config (daemon): layers, trust gate, file editor, watcher

Consumers: `Project.settings`, `project.updateSetting`, migration (#248): `../Sessions/AGENTS.md`. Agent resolution over the merged result: `../Agents/AGENTS.md`.

## Layers (`ConfigLoader.loadWithTrust`, `ProjectConfigs`)
- Merge, later wins per key: built-in (`ResolvedConfig` defaults; tint `TintHex.builtInDefault`) -> global `<home>/config.json` -> Shared `<repo>/.percolator.json` -> `Project.userSettings` (non-git User layer / migration fallback) -> User `<repo>/.percolator.local.json`. Non-git: global + `userSettings` only. Never throws: broken layer skipped + `ConfigIssue`.
- Image icon rules: `ConfigLoader.validatedIcon` -> `checkedIconImage` (`../Icons/AGENTS.md`); invalid -> ignored + issue. `userSettings` icon checked against `Project.path`. Icon decode is tolerant (unknown kind -> nil + issue; rest of layer applies). Resolution: `../Icons/AGENTS.md`.
- `readLayers`/`loadWithTrust(...).layers`: raw per-file layers, gated keys KEPT (merge strips them; `ProjectSettingsService` derives `sharedApplied`/`userApplied`), global-only keys dropped. `ProjectConfigs.layers(for:)` = one read.
- Missing file (ENOENT/ENOTDIR/dangling link) -> no layer, no issue; unreadable -> skipped + issue.
- Unknown keys: `ConfigSchema` walks nested tables/lists via each struct's `CaseIterable` `CodingKeys` and an exhaustive switch in `ConfigTable.schema(of:)`. A new config field = add the case and classify it (`.value`/`.userKeyed`/table/`.list`); no separate list. User-keyed maps: `env`, `agent.env`, `claude.settings`. Drift guard `ConfigIssuesTests`.
- Issue logging: `ConfigIssueLog` per source (`global config`, `project <id>`), re-logged only on change; no client channel. Global `sessions.autoName.references` issues are per project.
- Global-only keys (`removingGlobalOnlyKeys`: `claude`, `codex`, `remote`, `linkPreviews`, `xcslot`, `sessions.autoName.instructions`) are dropped from repo layers with an issue. `xcslot.shims`: `../Slots/AGENTS.md`. `claude.settings` paths absolute or `~`.

## Trust gate
- Repo layers = `.percolator.json` + the local file when git tracks it in any letter case (`isTracked`, `:(literal,icase)` pathspec) or it is a symlink/non-regular or its on-disk name isn't exactly `.percolator.local.json` (case-insensitive APFS opens `.Percolator.Local.json`; `ProjectConfigs.localFileKind`, `lstat` + dir listing; reported as `localTracked`, #516). An untracked regular file under the exact name is always trusted. Trusted-only keys (commands, `agent.permissionMode`, env, system prompt, `resolve` argv) apply only while `ConfigLoader.Trust.hash` equals `Project.trustedConfigHash`; any change stops honouring. Global and `userSettings` always trusted.
- `ProjectConfigs.status`: no items `noCommands`; honoured `trusted`; else `untrusted`/`changed`.

## `ConfigFileEditor`
- Only writer of the two repo files (`SessionManager+Settings` `apply(_:key:to:)`: `project.updateSetting`, migration User flush, `project.setDefault` provider switch; Shared only from a request with a `shared` side, never migration). Text edit of one key path keeping comments, order, indentation, CRLF; missing file + set -> `{"version": 1}` first; unchanged result -> no write.
- Non-JSON5-object input/result -> `.invalid(file:)` (`configFileInvalid`), never rewritten; IO -> `.io` (`internalError`).
- Never writes through a symlink: final component must be a regular file or absent else `.notRegularFile` (`configFileInvalid`), including removal and dangling links. `SessionManager.checkWritable` runs the same check before fallback/migration flush.
- Write: temp `.<name>.<uuid>.tmp` via `O_CREAT|O_EXCL` with the target's mode then `fchmod` before any byte; `rename(2)`.

## `ProjectConfigWatcher` (`SessionManager.configWatcher`)
- One FSEvents stream per git project root; relevant = `.percolator.json`/`.percolator.local.json` directly under the canonical root (`/var` vs `/private/var`) or the resolved icon image (`IconWatchPaths`); `.git` unwatched. 200 ms trailing debounce. Own writes trigger it; unchanged refresh -> no upsert.
- `startConfigWatcher` in `Daemon.start` after `ensureHomes`, before migration and `refreshAllSettings`. FSEvents refused: logged once, no polling.

## Host settings (`HostSettingsService`)
- `host.setSetting` (paired devices too; tool scopes denied). Allowlist (`HostSettingsService.edit`, pure): `sessions.autoName.enabled` bool; `.model` string|strings (trimmed, non-empty, <=128 B, no controls, no leading `-`, 1...8; one entry written as string); `.instructions` string (<=4 KiB; blank = remove)|unset; `.references` patterns (<=16, ICU-compiled, `(?<id>` required; written as `{pattern}` objects, same-pattern entry keeps `label`/`resolve`, a changed pattern is a new entry); `xcslot.shims` bool; `claude.binaryPath`/`codex.binaryPath` string (trimmed; blank = remove; absolute or `~`/`~/`, <=1 KiB, no controls)|unset (#457; handler then `refreshProviders`; `HostSettings.binaryPaths` = set ones); `xcslot.pool.<name>.budget` int 1...64 for a known pool (`SlotMonitor.poolNames`). Anything else -> `invalidRequest`, nothing written.
- Config keys go through `ConfigFileEditor` on global `config.json` (new file 0600; existing mode kept). Budgets: `SlotMonitor.setBudget` -> `PoolConfig.setBudget`; corrupt xcslot config -> `configFileInvalid`. `XCSLOT_BUDGET`/`XCSLOT_VM_BUDGET` in the daemon env override: write accepted, effective `SlotPool.budget` unchanged.
- `GlobalConfigWrites` (process-wide `Mutex`) serializes every global `config.json` writer (`HostSettingsService`, `RemoteConfigWriter`; both edit via `ConfigFileEditor`, the remote one as a 4-key `apply(edits:)` batch).
- Each set re-resolves (global layer only, `Probes`) and publishes via `StateStore.setHostSettings` (event only on change). Resolves chained in call order. Seeded silently at `Daemon.start` before serving; refreshed on every non-tool hello.
- `Probes.system`: `appleModelAvailable` = `SystemOnDeviceNameModel.availableNow`; `userShimsInstalled` from process env. Tests inject `Daemon(hostSettingsProbes:)`.
