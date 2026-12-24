# 0059. Entitlements turn on the simulator services they need

- Status: Accepted
- Issue: #1517

## Context

- ADR 0045 runs private simulators slimmed, and a project's entitlements only suggest services to keep. Nobody reads the suggestion until a test fails, and the failure doesn't point at slimming: an app reading back an `NSUbiquitousKeyValueStore` write failed on every slimmed simulator (`com.apple.kvsd ... No such process`) and was taken for a flaky simulator. With `icloud.cloudkit` kept it passed (iOS 27.0, 27.3).
- The feature table (#1365) maps entitlements to the service ids a feature was checked to need on a slimmed device. `simctl push` works with `connectivity.push` off; CarPlay and App Clips were never checked.
- When a run makes xcslot create the simulator, the device boots with the built-in defaults: the daemon sets its off-list only at its next look (60 s). A first run can miss even an explicit setting.
- xcslot is standalone (ADR 0030) and only the daemon reads the config layers (ADR 0045).

## Decision

An entitlement turns on the services its feature needs. Precedence: built-in defaults, then entitlements, then global `config.json`, `.percolator.json`, `.percolator.local.json`. An explicit value in any config layer wins over the entitlement, on the service itself or on its parent group. Every feature-table row with entitlements counts except push; push, CarPlay and App Clips stay suggestions. Every `*.entitlements` file the scan finds counts, whatever its target or platform; an unreadable file turns nothing on. An entitlement that disappears is a normal off-list change: a booted device reboots once nothing uses it.

The daemon scans a checkout fully on events (worktree creation, simulator ensure, service reads from the tool and Settings, daemon start) and caches the result; the 60 s look only re-checks the known files. It stores each open checkout's resolved off-list in xcslot through an additive JSON command, and xcslot gives that list to any private simulator it creates for the checkout, before the first boot. The services answer names the entitlement and file that turned a service on (new optional wire field); `simulator_services` and the project's Settings row show it.

This amends ADR 0045's "entitlements only suggest". Everything else in 0045, 0046 and 0048 stands.

Rejected:
- Keeping the default and warning at run: the first test still fails and somebody has to read the line.
- iCloud entitlements only: other features fail the same confusing way.
- Push too: `aps-environment` is common and tests rarely need `apsd`.
- xcslot reading the project's files: a second config reader, blind to the global config.
- xcslot asking the daemon during a run: a standalone tool would depend on a running daemon.
- Matching files to iOS targets: needs Xcode project parsing, which can fail and miss a file.
- A full scan every 60 s, or a file watcher per checkout: cost for every open checkout, even idle.

## Consequences

- An entitled project works on a slimmed simulator without setup, and pays the memory of the services it declares. A Mac-only target's entitlement can turn on a service no simulator test needs; an explicit `false` turns it off.
- A verified feature-table row's entitlement is now a default, not a hint: adding one changes projects' simulators.
- A run started seconds after an edit can still miss it, and a new entitlements file waits for the next full scan.
- xcslot's store holds a list per checkout, dropped once the checkout's folder is gone. With an older xcslot, new devices are corrected at the 60 s look, as before.
