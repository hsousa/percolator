# 0016. One agent surface per tab region, kept across agents; per-agent view state lives outside the views

- Status: Accepted
- Issue: #786 (epic #625)

## Context

`SurfaceBody` gave the agent tab `.id(agentID)`, so every session switch tore down one agent surface (transcript host, composer, status bar, banners) and built another. After ADR 0014 the transcript's own work is under 2 ms, yet the first frame of a switch to a warm agent still took 47.6 ms (LargeTranscript, `perf.sh --trace`, M5 Pro, median of 10) against a target of 2 frames (33 ms). Measured on the same build with throwaway spikes:

| variant | `session.switch` median (min-max) | main-thread CPU |
|---|---|---|
| surface rebuilt per agent | 47.6 ms (44.0-54.1) | 45 ms |
| surface kept, transcript host replaced | 42.6 ms (39.2-46.0) | 39.5 ms |
| surface kept, transcript table kept and refilled | 26.4 ms (23.9-31.3) | 26.7 ms |

The SwiftUI rebuild of the surface is ~5 ms. The larger part belongs to replacing an AppKit-backed host: the key-view loop pass on inserting it (5.3 ms), new row views and cells (4.3 ms), dealloc of the old table and its accessibility elements. The workspace, tab strip and `SurfaceBody` bodies re-run once per switch and cost under 1.5 ms together.

The identity was also what reset per-agent view state (`@State` in `AgentSurfaceView`, `Composer`, `TranscriptView`, the table coordinator's scroll and row state, `AgentTab`'s lease). Without it that state needs an owner.

## Decision

An agent tab region shows one `AgentSurfaceView` and one transcript table for as long as it shows an agent: the agent is an input that changes, not an identity. On an agent change the table is retargeted and refilled from that agent's warm layout store (ADR 0014); no AppKit-backed host is replaced.

State that is in flight or must come back lives in a per-agent state object (PercolatorUI), one per (window, agent), owned by the window's `SceneModel` beside `ComposerDraft`: until the agent is gone or the window closes, memory only. The surface is handed that object and keeps `@State` only for what is the same for every agent (measured sizes, hover). The tab's `AgentSession` lease and per-session objects (`LinkPreviewer`, `TranscriptFiles`) are retargeted in the pass that first shows the new agent, never a frame later. Rare pure-SwiftUI leaves whose state is throwaway (provider and limit banners, status bar popovers, todo strip, pending-request cards) keep `.id(agentID)`.

Rejected:
- Surface kept, transcript host replaced per agent: simplest transcript state, measured 42.6 ms.
- Keep `.id(agentID)` and trim the rebuild (key-view loop, teardown, layout): no set of such cuts reaches 33 ms.
- A per-window cache of whole surfaces: memory and re-attach state per agent, cold switches stay slow (as ADR 0014 found for cells).
- Reset `@State` by hand on agent change: every later `@State` is a bleed between agents, and the first frame shows the old agent's values.
- Per-agent state evicted with the warm sessions (`HostScope`): shared by every window showing the agent, and the 9th agent loses in-flight composer state.
- Per-agent state persisted with the window: persisted row ids outlive the rows.

## Consequences

- A switch between warm agents builds no surface and inserts no AppKit host; `session.switch` ends on a transcript table made or retargeted since the click.
- New `@State` under the agent surface is a decision: per-agent (state object), same for all agents (`@State`), or a throwaway leaf under `.id(agentID)`. Never an `NSViewRepresentable` under a per-agent `.id` (it pays the insert and key-view loop pass again); a guard pins the leaves.
- View state now survives a switch away and back (composer selection and notice, an in-flight send), which makes restoring scroll position, pin and expanded rows per agent possible; a remembered anchor whose row is no longer loaded falls back to the bottom.
- A kept AppKit field carries what AppKit keeps in it (undo history, marked text, first responder): each needs an explicit per-agent rule.
- Per-agent state must be dropped with its agent, session, host and window (`SceneModel.clearHostState`, `projectsChanged`), like `ComposerDraft`.
- iOS keeps rebuilding until its transcript host exists (#643); the state object is shared code, so it adopts the same rule then.
