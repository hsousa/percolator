# 0036. Peers accept a window of protocol versions

- Status: Accepted
- Issue: #1142

## Context

`ProtocolVersion.current` rises on every wire addition, and `VersionGate` accepts only a hello with exactly that
version. So every peer pair (iPhone and Mac, Mac and a remote Mac, the Mac app and its bundled daemon, the menu bar
helper, `percolator-mcp`) must run builds of one protocol. Once public, the Mac updates through Sparkle within hours,
the iOS app through public TestFlight (Beta App Review, manual updates), and each ships on its own schedule: exact
match strands one side after every release. Older clients already skip events and envelopes they can't decode and
ignore unknown fields; an older daemon answers an unknown request `invalidRequest`.

## Decision

Each build has `current` and `minimumPeer`. `Hello`, `Welcome` and `VersionMismatch` carry both; a peer that sends no
`minimumPeer` counts as exact match. A connection is accepted when each side's `current` is at least the other's
`minimumPeer`, and both keep the peer's `current`. Clients gate every request newer than the floor through a
`ProtocolFeature` `since` table; a daemon answers an unknown method with the new error code `unsupported`. The daemon
relies on client tolerance and filters an event or field for an older peer only where that peer would act wrongly.
Removals keep a shim until the floor passes them; a breaking change raises `minimumPeer` deliberately, and only to a
version the other app shipped at least 90 days ago (TestFlight builds expire after 90 days), which the release script
enforces. A guard over the pinned `WireSurfaceTests` tables requires `minimumPeer...current` to only add, and golden
JSON frozen with each floor must keep decoding. Locally, an older daemon in the window is used and replaced silently
when idle (ADR 0006 drain); the prompt is only for a peer below the floor. Below the floor, the refusal names the side
to update. `minimumPeer` tracks `current` until the first public release, which freezes the first floor.

Rejected: exact match with joint Mac + iOS releases (still breaks during review lag and for anyone who doesn't update,
and Mac-to-Mac has the same problem); capability lists in `Welcome` (a second source of truth beside the version);
the daemon downgrading every message per peer (touches every encoder); keeping `invalidRequest` for unknown methods
(a missed gate reads as a malformed request); old-build interop runs in CI (deferred until release tags exist).

## Consequences

- Mac and iOS release independently; app versions say nothing about compatibility, the protocol window does.
- Every new request needs a `ProtocolFeature` entry and a client gate; every removal needs a shim for the window. The
  root AGENTS.md "peers must match exactly" rule becomes the window rule.
- Changes in meaning that keep the wire shape are not caught by the guard: review and the shim rule cover them.
- An app update no longer forces a daemon restart while the running daemon is in the window.
