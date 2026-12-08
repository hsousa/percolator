# 0045. Private simulators run slimmed

- Status: Accepted
- Issue: #1309

## Context

- Measured 2026-12-08 (64 GB, macOS 27.2, iOS 27.0 and 27.1; `docs/internals/simulators.md` Footprint and slimming): an idle booted simulator runs 200-290 processes and 8-12.5 GB, not the 2.2 GB ADR 0044 assumed. ~70% is dirty `__DATA_CONST` private to each process (40-90 MB each), so the cost follows the process count, not a few heavy services.
- launchd in a simulator reads a per-device `disabled.plist` (`/private/var/tmp/com.apple.CoreSimulator.SimDevice.<udid>/`) at boot. Disabling 144 labels in 13 service groups cut an idle device to ~107 processes / 3.5 GB (-72%) with SpringBoard, Safari, network and keyboard working. CoreSimulator merges its own entries into the file at each boot and keeps ours.
- Some apps need a disabled service (a CloudKit app needs iCloud), so a project must be able to keep one on.
- `xcodebuild` boots its destination itself, through xcslot's shim; xcslot is standalone (ADR 0030) and reads no Percolator config. Only the daemon reads the config layers.

## Decision

Every **private** simulator (created by xcslot `SimAPI.ensure`: `sim ensure --private`, isolation, the daemon's `simulator.ensure`) runs slimmed: launchd services in a re-derived table of groups and subgroups (widgets/wallpaper, Siri and Apple Intelligence, Spotlight, iCloud, PIM, family/Screen Time, health/home/fitness, photos, first-party apps, messaging, connectivity, telemetry, other) are disabled by default; StoreKit and Safari/web stay on. The person's own and outside simulators are never touched.

A config key `simulators.services` (map of group or subgroup id -> `true` keep running / `false` turn off; unset = built-in default) merges per id across the layers: built-in -> global `config.json` (host defaults, Settings) -> shared `.percolator.json` (project needs, checked in) -> `.percolator.local.json`. Not trust-gated. The **daemon** resolves it per checkout and stores the resolved off-list on the device's xcslot registry entry at ensure and on every config change; **xcslot** writes `disabled.plist` from that entry (merging, never overwriting CoreSimulator's entries) before any boot it performs and checks it at ensure. A changed set on a booted device applies by a reboot as soon as nothing uses it (no lease, hold or stream). Agents read and set the project's services with a `simulator_services` tool (writes the shared file, no prompt; entitlements only suggest), see a one-line note from xcslot when a slimmed device is ensured or booted, and a marker in `simulator_list`. After boot xcslot reports table labels the runtime doesn't have.

Rejected: slimming every registry-owned or every simulator (the person's devices); opt-in per project (most of the saving never happens); raw launchd labels in config (they drift between runtimes, typos do nothing); keep/disable lists (don't merge per id); xcslot reading `.percolator.json` (a second config reader); the set in the session environment (stale after a change); rebooting at once (kills runs).

## Consequences

- A test that needs a disabled service fails until its project keeps the service on; the note, marker and tool are how an agent finds that out.
- `disabled.plist` lives outside the device folder: a host reboot or `simctl erase` may drop it, so xcslot checks it at every ensure, not only at create.
- The service table is ours to maintain per iOS runtime; the drift report is the signal.
- ADR 0044's cap (Auto = max(2, GB/16)) was sized on 2.2 GB per device; it is re-measured with slimmed devices and superseded by a new ADR if it changes.
