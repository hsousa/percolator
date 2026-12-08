# 0044. Booted simulators are capped by eviction and kept alive by pins

- Status: Accepted; amends 0027
- Issue: #1300

## Context

- Observed 2026-12-07 (64 GB, 18 cores): 6 booted simulators, ~1,290 processes, swap 23.4 of 24.6 GB, the xcslot memory gate (#685) at kernel warn, builds waiting with 1 of 3 xcode slots used. An idle booted iOS simulator measures ~212 processes and a 2.2 GB footprint, so 6 × 212 ≈ the observed process count: the idle baseline, not the test runs, was the load.
- ADR 0027 bounds simulators only by the daemon's 20-min idle shutdown (#1018) of registered (`name`d) devices; nothing bounds how many are booted at once, and the memory gate only waits (it fires at kernel warn, already in swap). 0027 rejected a hard boot cap: builds would wait on other sessions' devices.
- `xcodebuild` boots its destination itself; Xcode and Simulator.app boot devices Percolator never sees until they are up. Only the daemon sees every use (tabs, holds, attaches, other daemons' use locks); xcslot is standalone (ADR 0030) and can't.

## Decision

The **daemon** keeps every booted simulator on the host in an inventory (owned = registered with a `name`; else outside) with a reason it stays up, sampled every 5 s (CPU + footprint of its `launchd_sim` tree, 15 min in memory). A host setting `xcslot.simBootCap` (`Auto` = max(2, physical GB / 16), 0 = off) is a **soft** cap: every booted simulator counts, outside ones included; when the count exceeds the cap the daemon shuts down evictable devices, least recently used first, until it fits or none is left. A boot never waits. Evictable = owned, booted, and for at least 2 min: no lease, no service hold or attach, no live stream to any client, no pin. While xcslot reports a ticket held for memory (`memoryHold`), the daemon also evicts below the cap, one device per check, least recently used first; a pinned device only once nothing else is evictable and the hold has lasted over 10 min. The #1018 20-min idle shutdown is unchanged (an open tab still protects below the cap). A **pin** keeps a device booted: automatic for 30 min on the devices a session last used when it reports (`session_report`) or sends a notification, and explicit through `simulator_keep` (1–120 min, extends). Outside simulators are never shut down automatically; the person may shut any one down from the build queue (confirmation for in-use and outside ones).

Rejected: a shared per-type simulator pool with tickets (app state and installed builds leak between sessions; erasing on hand-off costs a cold boot; long-lived tabs need sticky ownership anyway); counting simulators as xcode-pool weight (builds wait behind devices nobody uses, nothing is freed); a hard cap where the boot waits (0027's reason stands); enforcement in xcslot (it can't see tabs or holds since #1060); any open tab protecting a device over the cap (forgotten tabs pin devices for days); shutting down outside simulators automatically (may be the person's).

## Consequences

- A simulator tab not streaming to any client can lose its device when over the cap or under pressure; showing it boots the device again (~10–20 s). Agents that leave something for the person to see rely on the automatic pin or `simulator_keep`.
- A new in-use source must join the evictability test as well as the idle-shutdown and expiry ones (`Simulators/AGENTS.md`).
- Without a daemon nothing is trimmed: standalone xcslot keeps today's behaviour.
- Outside simulators count against the cap, so on a Mac where Xcode keeps several booted, owned ones are evicted sooner.
