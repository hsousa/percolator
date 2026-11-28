# 0031. The Xcode is chosen per session, project or repo, by version; xcslot owns the Xcode facts

- Status: Accepted
- Issue: #1053 (amends 0027, 0029)

## Context

- A build uses its process's `DEVELOPER_DIR`, else `xcode-select`. Only config `env`/`agent.env` or an inline variable pick another Xcode; nothing lists installed Xcodes, reads a repo's `.xcode-version`, or offers a per-session choice.
- xcslot already resolves everything per process from `DEVELOPER_DIR` (VM routing, `vm image create` via `xcodebuild -version`).
- ADR 0030: xcslot is standalone; machine facts are its own; Percolator policy reaches it only as env; the daemon talks to it through the JSON CLI only. Stores are per home, Tart images host-wide.
- `vm image update` deletes every other build's image (0029), so one home's update can delete an image another home's Xcode needs.
- Cirrus image manifests carry no Xcode build (only disk size and upload time); a mismatch shows only after the ~60 GB pull. Tags: `27`, `27.1`, `27.2`, `27-beta-6`, `latest` (2026-11-28).
- Private sim names carry no runtime (0027); ensure falls back to the newest runtime, which an older Xcode can't run.

## Decision

Precedence, highest first: explicit `DEVELOPER_DIR` (inline, config `env`, `agent.env`) > session override > project setting > the repo's `.xcode-version` > `xcode-select`. The session override is an optional `Session` field that dies with the session; the project setting is a daemon project property (like `defaultProvider`), host-local. Both store a version or build (`27.2`, `27C5050`), never a path; the daemon resolves it at each launch through `xcslot xcode list --json` into `DEVELOPER_DIR` and falls back to the default with a warning when it resolves to nothing. A change applies to new agents and terminals only. Agents get no prompt text: the env carries the choice, `xcslot xcode list` answers questions.

xcslot owns the Xcode facts: `xcode list --json` (path, version, build, beta, selected; Spotlight by bundle id plus `/Applications`, `~/Applications`); the shim honours `.xcode-version` when `DEVELOPER_DIR` is unset (exact version or build; a major alone = newest release of it; not installed = default Xcode plus one stderr line, fail open). `vm image create|update --xcode <version|path>` sets up any installed Xcode; before pulling it checks the registry's tags (none: fail at once listing them; a beta maps to `<major>-beta-<n>` when its number is readable), and still verifies the build after the pull. `update` deletes only images whose build matches no installed Xcode and that aren't in use (host-level lock), decided from the Xcodes on disk, never a home's config. Sim ensure picks the newest runtime the active Xcode supports; a checkout holds one private sim per (device name, runtime), registered under both; names unchanged.

Rejected: path identity (breaks on rename/in-place update); config key `xcode` (overlaps `.xcode-version`, needs the trust gate); no session layer (a beta trial would change the whole project); failing on a missing `.xcode-version` Xcode (blocks anyone without it); a prompt line or MCP tool for agents (cost in every session; an agent changing every later launch); restarting running processes on change; `update` sparing only same-version builds (85 GB leftovers) or never deleting (one more command); runtime in sim names (amends names for a rare case); no pre-check (dead 60 GB downloads).

## Consequences

- The daemon never scans for Xcodes or reads `.xcode-version`; only xcslot does. A repo file works in terminals and without Percolator.
- `Session` and `Project` gain optional wire fields; `ProtocolVersion` bump.
- 0029: `update` no longer deletes every other build's image; images of uninstalled Xcodes go at the next update. Settings sets up one image per installed Xcode by API call and offers a source only after a failed pre-check.
- 0027: the private-sim registry is keyed by (name, runtime); two same-named devices may show in Simulator.app.
- Out of scope: installing Xcodes, the daemon's own CoreSimulator use (host-wide).
