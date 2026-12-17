# 0051. The simulator boot cap is sized on macOS 27.3 footprints

- Status: Accepted; amends 0044
- Issue: #1466

## Context

- ADR 0044 sized `xcslot.simBootCap` Auto at `max(2, physical GB / 16)` assuming ~2.2 GB per booted device; ADR 0045 then measured 8-12 GB (3.5 GB slimmed) on macOS 27.2.x and asked for a re-measure.
- The 27.2.x per-process `__DATA_CONST` copy was a host bug (`docs/internals/simulators.md` Footprint and slimming). Fixed host, measured 2026-12-17 on this Mac (64 GB, macOS 27.3) with `footprint` over each device's `launchd_sim` tree: three slimmed devices (iPhone Duo on iOS 27.1 and 27.3, iPad Pro on 27.3), 96-102 processes, 0.78-1.01 GB each. A stock (unslimmed) device on a 27.3 host: ~1.9 GB, 209 processes (#1367); an unslimmed parallel-testing clone costs 1.0-1.3 GB more than a slimmed one.
- Agents were also told to `simulator_close` a device they switched away from, although idle shutdown (20 min) and cap eviction already reclaim it and a reboot costs 10-20 s.

## Decision

Auto = `max(4, physical GB / 8)` (GB = 2^30): 4 on 32 GB, 8 on 64 GB. Sized on the stock figure (~2 GB: outside devices, clones before slimming, projects keeping services on), so the worst case is about a quarter of memory. Eviction, pins, idle shutdown and `memoryHold` reclaim are unchanged, so a host under pressure (a 27.2.x host, where a device costs 8-12 GB) still sheds devices through the memory gate. The `simulator_open` reply no longer tells an agent to close the device it switched away from; `simulator_close` stays for freeing memory at once.

Rejected: a cap derived from measured per-device footprint (needs samples before the first boot, and the memory reclaim already reacts to real pressure); keeping GB / 16 (evicts at 3-4 devices that use ~3-4 GB on a 64 GB Mac).

## Consequences

- An explicit `xcslot.simBootCap` is unaffected; only Auto moves.
- Hosts on 27.2.x boot more devices before eviction; the memory gate (#685) and reclaim still apply.
- `docs/internals/simulators.md` Cap and reclaim, the Settings copy and the build-queue guide carry the new formula.
