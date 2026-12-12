# 0048. Services turned on start live; turned off wait for the reboot

- Status: Accepted
- Issue: #1363

## Context

- ADR 0045 applies a changed service set to a booted private simulator only by a reboot once nothing uses it (no lease, hold or stream). An agent that just kept a service on for a test can't see that reboot and waits for it, or forces one.
- Measured 2026-12-12 (macOS 27.2, iOS 27.0, iPhone 18 Pro, a slimmed device): launchd in a simulator loads a disabled job only after `launchctl enable system/<label>`. `bootstrap` and `load -F` of a disabled job fail ("No such file or directory"). After `enable`, `bootstrap system <plist>` loads it at once. The plist path must be the host path into the runtime root, because the path seen from inside the simulator fails for jobs with a `UserName`. Daemons, agents and LaunchAngels behave the same.
- `enable` makes launchd write `<label> => false` into the device's `disabled.plist`, an entry the ADR 0045 merge rule never overwrites, so turning that label off again would silently do nothing.
- The `PostLogOutSync` agents (`*.sync`) never load in a simulator, not even at boot.
- Stopping a job (`bootout`) kills a daemon that a running test or app may be talking to.

## Decision

When `xcslot sim services` changes a **booted** private simulator's list, it starts every table label the change turned on, right away: `print`, else `enable` + `bootstrap` by host path, then `print` decides. It reports the labels that are `started` and those that `startsAtNextBoot`. A `PostLogOutSync` agent is only enabled and listed in neither; a label the runtime lacks is skipped. The labels it enabled are recorded on the registry entry (`servicesLive`): their `false` entries are xcslot's to set `true` or remove, and the next write while the device is shut down does that and clears the record. The daemon skips the reboot when the change only turned services on and all of them started. Otherwise (something didn't start, or the change also turned services off) it marks the reboot as in ADR 0045. Services turned off never stop live. This amends ADR 0045's "a changed set on a booted device applies by a reboot".

Rejected: `bootout`/`unload` for services turned off (kills what a test may be using; the memory saving can wait for the reboot); treating every table label's `false` as ours (breaks the ADR 0045 merge rule's guarantee to other writers); `launchctl disable` right after the start, to keep the file free of `false` (a boot nobody prepared would then run without the kept service); rebooting at once (kills runs, as in ADR 0045).

## Consequences

- A kept service is usually available within seconds on a device in use; the agent sees which labels started and which wait for the reboot.
- A started job is loaded and launches on demand, as after a boot. Running-at-load jobs run at once.
- An older xcslot that rewrites the registry drops `servicesLive`. A label started live and later turned off while the device is shut down then keeps launchd's `false` and stays on until the device is erased. This needs mixed binaries in one store and is accepted.
