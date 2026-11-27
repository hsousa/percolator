# 0013. xcslot per-job timeline: store files written by xcslot, streamed by the daemon

- Status: Accepted; amended by 0030
- Issue: #609

## Context

A job's live state (output ring `OutputLog`, `RunMeter` memory samples, watchdog CPU) exists only in the `xcslot` process's memory. `percolatord` reads the store but never spawns, enqueues or admits jobs (`Slots/AGENTS.md`). The store `v1/` is shared with other worktrees, Debug/Release and non-Percolator callers; older `xcslot` binaries on PATH keep running against it. Output is captured only when fd 1/2 is a pipe, socket or regular file and the watchdog is on. The person wants a live per-job view (log, test progress, CPU/memory) for builds, tests and VM runs, also for finished and failed runs.

## Decision

`xcslot` writes a timeline per ticket under `v1/live/<pool>-<seq>-<pid>/`, created at enqueue: `meta.json` (ticket fields, `parent` = inherited `XCSLOT_TICKET`), `events.jsonl` (queued, waiting/memory/device lease, backfilled, prioritized, admitted, test started/passed/failed via `TestProgress`, time-limit hit, stall, exit), `samples.jsonl` (every 2 s from the `RunMeter` thread: tree CPU%, summed `phys_footprint`, process count) and `output.0`/`output.1` (ANSI-stripped lines, 2 x 1 MiB rotating segments, batched writes <= 250 ms). On by default, `XCSLOT_TIMELINE=0` off; write failures never change a run (fail open). Terminal or watchdog-off runs write no output, the rest still. Kept after exit; pruned at enqueue (> 24 h or beyond the newest 50 finished). The daemon only reads: `slots.follow {jobID}` streams a snapshot (meta, events, samples, last 500 lines) then deltas (<= 4/s) from a vnode watch held only while followed; `slots.unfollow`; one-shot `slots.timelines` lists retained timelines. Host-level, remote allowed like `slots.*`. Mac: one utility window per job, Recent runs in the Build Queue pane.

Rejected: per-ticket unix socket served by `xcslot` (history lost at exit/daemon restart, connection lifecycle on both sides); daemon-only sampling (no output for pipe runs); always or PTY interposition for terminal runs (breaks isatty / touches delicate job-control code); raw ANSI bytes (every reader handles escapes); polled one-shot reads (latency, client polling).

## Consequences

- `live/` is additive v1 format: new fields optional, decode tolerant; incompatible change -> `v2/`. Older `xcslot` binaries write none (view: "no timeline"); a dir with no exit event and no live ticket = ended, no exit recorded.
- Disk bounded per ticket (~2 MiB output + small JSONL) x 50 retained.
- The daemon never writes or prunes `live/`; `xcslot` is the only writer and pruner.
- Guest-side VM stats and an iOS view are follow-ups; build-phase parsing is out.
