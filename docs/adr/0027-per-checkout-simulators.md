# 0027. Each checkout gets its own simulators; xcslot rewrites name destinations to them

- Status: Accepted; amended by 0030, 0031, 0044
- Issue: #1007

## Context

- `xcodebuild test -destination 'platform=iOS Simulator,name=…'` is the common form; the device lease (#487) covers only `id=` destinations, so two sessions share one device and collide.
- A per-worktree simulator exists only when a project script calls `xcslot sim ensure` (#493). Projects must get isolation from Percolator alone (#1005, #809).
- `simulator_*` tools without `udid` need exactly one booted simulator machine-wide; raw `simctl … booted` lands on whichever is up.
- The daemon already puts `xcodebuild`/`swift` shims on agent and terminal PATH (#274); `sims.json` registers sims per worktree path, and archive + the ownerless sweep delete them.

## Decision

A private simulator belongs to a **checkout** (session root path), one per requested device name, named `ptr-<project>-<checkout dir>-<device type>`, registered in `sims.json`. The daemon sets `XCSLOT_CHECKOUT=<session root>` on every agent and terminal launch. The `xcodebuild` shim, for `test`/`test-without-building` only, rewrites each `-destination` `name=X` (X a device type or stock device name; `OS=` picks the runtime) to `id=<private UDID>`, created lazily with the `sim ensure` logic, and the device lease then covers it. `id=` destinations, custom-named devices, missing runtimes, builds and runs without `XCSLOT_CHECKOUT` stay untouched. A rewrite prints one stderr line; any failure (simctl error, ensure lock > 30 s) runs the command untouched with a note (fail open). Opt-out: host setting `xcslot.simIsolation` (default on) and `XCSLOT_SIM_ISOLATION=0` per run; no per-project key. `simulator_*` tools without `udid` resolve among the session's checkout sims only. The daemon shuts a private sim down after 20 min idle and deletes it after 14 days untouched; archive/ownerless sweep delete as today.

Rejected: per-session ownership (pooled worktrees would create and cold-boot a sim per session); daemon creating sims eagerly or over its socket (cost for non-iOS sessions; xcslot would depend on a daemon); agent-only rewriting (terminals collide too); one sim per checkout (an iPad test would run on an iPhone); checkout from cwd git root (a `cd` changes the owner); fail closed (a flaky simctl would stop every iOS build); a hard boot cap (builds would wait on other sessions' devices).

## Consequences

- People's commands are rewritten: the stderr line is the contract that says so; `id=` is the escape hatch besides the opt-outs.
- `XCSLOT_CHECKOUT` is an env contract between daemon and xcslot: older xcslot ignores it (no isolation), newer xcslot without it does nothing.
- Project-root sessions on one checkout share their private sims.
- Registry entries gain optional fields (name, last used); older writers ignore them (store stays `v1`).
- Bare `simctl` (not via `xcrun`) and paired-watch setups are not isolated.
