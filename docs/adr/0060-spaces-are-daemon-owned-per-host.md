# 0060. Spaces are owned by the daemon, one set per host

- Status: Accepted; the workspace per space superseded by 0067
- Issue: #1578

## Context

A host can hold many projects, and flat sidebar groups (#304) only label sections of one list. A person wants to keep work, personal and side projects apart and see one at a time. The daemon owns the sidebar layout: an ordered list of top-level entries, each a project or a group, edited by `sidebar.apply`. The layout is persisted and sent whole to every client, and apps and daemons of different versions connect inside a protocol window (ADR 0036). Selection and collapsed state are per client.

## Decision

Each host has an ordered list of spaces, owned by its daemon and never empty. A space has an id, a name, an icon and a colour. The layout stays one list of entries, and each top-level entry optionally names its space; a missing or unknown space reads as the first one. A project in a group is in the group's space. The daemon creates a first space named "Main" once, when it loads a layout without any, and names every entry's space whenever it changes the layout: reading "first" for a missing one is only a fallback, since reordering spaces would otherwise move those entries. Space edits are new `SidebarOp`s, and an op that carries a space counts its index within that space. The icon is an object with one key naming its kind (`symbol` first), so other kinds can be added; an unknown kind draws the name's first letter. Space names are unique on a host, and group names stay unique across the whole host, not per space. Which space a window shows, and what it last showed in each, is per client (`ClientSceneState`).

Deleting a space names the space its entries move to and is one atomic op; the last space can't be deleted. Removing the projects instead is the client removing each one through `project.remove`, then deleting the space, so a failure leaves the space with what remains.

Rejected: spaces across hosts (no daemon could own them, and an offline host leaves holes); merging same-named spaces of several hosts (names, order and icons can disagree); a separate layout per space (an older app would see only one of them); projects outside any space (every feature would handle a second case); spaces replacing groups (several labelled sections at once would be lost); spaces with settings of their own (moving a project could silently change its account; can be added later).

## Consequences

- An older app shows every project in one list. A move it sends without a space keeps the project's or group's space, except that a project moved into a group takes the group's.
- A group an older app creates takes its first member's space, or the first space when it is empty.
- An app connected to an older daemon hides everything about spaces.
- Anything that shows a session or project must also show its space, or the sidebar doesn't list what is open.
- The host workspace planned in #1412 becomes one workspace per space.
