# 0055. Panel props are descriptors, with values set per scope in Settings

- Status: Accepted
- Issue: #1486

## Context

`panel.json`'s `props` (ADR 0050) was a plain map of names to defaults. Every declared prop was asked in the palette's form before the panel opened, and the tab stored them all, so a prop that is really a setting with a good default could be neither silent nor set once. The manifest is a contract with panel authors and had already shipped in betas. Settings already holds per-panel refresh overrides, in the scope that defines the panel (#1429).

## Decision

Each entry of `props` is a descriptor, `{default, ask, kind, label, help, options}`; a value that isn't an object is shorthand for a plain default. An object is always a descriptor. Only props with `ask: true` are asked when a person opens the panel. `kind` is `text`, `textarea`, `picker` or `toggle`, the words of the panel form's fields. A run's props are the manifest's defaults, then the values set in Settings, then the tab's own. Settings values live in the host's global `config.json` (`panels.props.<panel>.<prop>` for host and bundled panels, the same under `panels.projects.<id>` for a project's own), and only the person sets them. `panelAPI` stays 1.

Rejected: separate `ask` and `propInfo` keys beside plain defaults (one prop described in three places that must be kept in step); a bare `ask` list (raw names as labels, no multiline editor); asking every prop unless told otherwise (settings stay in the way by default); copying the values in force into each tab (a changed setting would reach only new tabs); per-project values for host panels (a further merge layer, left to its own issue).

## Consequences

- An object default must be written `{"default": {...}}`. A daemon older than this passes a descriptor to the program as the prop's value.
- A tab stores only what its opener passed. Never write defaults or Settings values into a tab's props: silent props follow Settings, and a change reruns open tabs.
- A prop name holds no dot, since it is the last part of its settings key.
- A saved value that no longer fits its descriptor is ignored, never an error, so editing a panel can't break it.
- Prop values are plain text in the config and visible to agents (`panel_list`): they are not a place for secrets.
