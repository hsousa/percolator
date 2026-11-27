# 0030. xcslot is a standalone tool; percolatord is a client of its API; one store per Percolator home

- Status: Accepted
- Issue: #1046 (amends 0013, 0027, 0029)

## Context

- `xcslot` owns the build/test queue, admission, device lease, watchdog, timelines, simulator isolation and VM runs on a flock store (`$XCSLOT_HOME/v1`). Its wrapper process must stay the parent of the real tool (signals, tty job control, exit code, watchdog kill) in any design.
- The daemon is coupled to it by shared code and on-disk formats, not an API: Core links `Slots`, reads the store directly (`SlotStore.snapshot` even sweeps stale holders), re-runs `Admission.walk` for holds, writes `priority` files, signals ticket pids, reads `live/` timeline files, expires and deletes sims under xcslot's ensure locks, shares `SimEnsure` with `simulator.ensure`, polls the `vm-screen-run` marker, installs the shims. Each rule has two callers that must agree. Only `vm image *` (#1044, #1045) goes through the CLI.
- One store is shared by the Debug and Release daemons, so both bundled xcslot versions meet in it: mixed-version rules, v1 freeze, one budget for both. Side-by-side Debug + Release is a Percolator-developer case only.
- Moving the engine into percolatord (on its database, ADR 0026) was weighed: liveness (pid + start time + kqueue) and restart survival (persisted tickets, reconnecting waiters) are solvable, but every build would depend on the daemon (a broken daemon blocks building its fix), the wrapper<->daemon channel would be a frozen protocol crossing every update, log volume would go through the daemon, and it is a rewrite of a working engine.
- Percolator and xcslot may later become separate open-source projects.

## Decision

`xcslot` is a standalone tool whose store format is private to it; standalone use (`install-xcslot.sh --shims`, user PATH shims) is supported, and Percolator-specific behaviour enters only through env (`XCSLOT_CHECKOUT`, `XCSLOT_CHECKOUT_LABEL`, `XCSLOT_SIM_PREFIX`, ...). percolatord is a client of its JSON CLI only: `status`, `watch` (long-lived, JSONL: queue changes with holds and positions computed by xcslot, screen-run events), `follow <job>` (long-lived, JSONL timeline), `prioritize`, `cancel`, `sim list|ensure|delete|expire`, `shims install`, `vm image *`. Every document and line carries `"api": 1`; fields and kinds are only added and decoded leniently; a breaking change is `--api 2`, with the old version kept until clients move. Core depends only on a dependency-free `SlotsClient` target (API models + process runner) in `PercolatorSlots`, never on `Slots`; it stays in this repo until extraction.

Each Percolator home has its own store: the daemon sets `XCSLOT_HOME=<PercolatorHome>/xcslot` on its launches; without it xcslot uses its own default. Private sim names take their prefix from `XCSLOT_SIM_PREFIX` (default `xcslot-`; Release `ptr-`, Debug `ptr-dev-`). The `vm` pool is per home (side-by-side homes can exceed Apple's 2-VM cap; the extra run fails as a VM failure). VM image locks are host-level, beside the images (Tart's images are shared host-wide), whatever `XCSLOT_HOME` is. `SimUseStore` (#1029) becomes daemon state under its home. Cut-over starts fresh: running jobs finish in the old store, history, timelines and priorities start empty, `sims.json` is imported once.

Rejected: engine in percolatord on its database (single point of failure for every build, frozen wrapper protocol across updates, rewrite); status quo coupling (two callers per rule, store format frozen by a client); a resident `xcslotd` socket server for streams (a daemon's restart/version/auth problems inside xcslot); Core decoding with its own models (drift caught only by contract tests); shared store across homes (one budget, mixed versions); home hash in sim names (opaque names); host-level `vm` seats (cross-store admission for a rare case); migrating history and timelines (they rebuild themselves).

## Consequences

- The store layout, its locks and its v1 rules become xcslot-internal: it may change them (or move to its own SQLite) without a daemon change. The daemon never opens a file under `XCSLOT_HOME`; `LayeringGuardTests` forbids `import Slots` outside `PercolatorSlots`.
- The JSON API is the frozen contract (with exit codes and `WaitMessage` formats): additive, lenient, `api`-versioned, pinned by contract tests in `PercolatorSlots`.
- 0013: the daemon follows timelines through `follow`, not `live/` reads; xcslot remains the only writer and pruner. 0027: names take the env prefix; the registry is per home. 0029: the "daemon offers setup by calling xcslot" pattern becomes the only integration; image locks move host-level.
- Session awareness stays in the daemon: xcslot knows owners/tags and priorities from env and commands, never sessions; policy (focus first, cancel an agent's jobs) is pushed through `prioritize`/`cancel`.
- Debug and Release queue independently and may overload the Mac when run side by side; accepted.
- Migration is one sub-issue per coupling point under #1046; each ships alone; the guard lands last.
