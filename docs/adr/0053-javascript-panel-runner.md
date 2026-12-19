# 0053. Bundled panels are JavaScript run by a JavaScriptCore runner

- Status: Accepted
- Issue: #1433

## Context

A panel is any program that reads JSON on stdin and prints one view tree (ADR 0050). Percolator ships panels too (My issues, with PR queue, Branches & worktrees and Project board to follow), and #1414 decides that a person can Customize a bundled panel: copy it under the same name, compare it with a newer bundled version, reset it. That only works if the bundled panel is source a person can read and edit. A compiled helper makes the copy a `panel.json` pointing at a binary. Bundled panels must also run on a stock Mac with nothing installed: no Node, Python (`/usr/bin/python3` is a stub that asks for the command line tools), Deno or Bun. Shells and `jq` ship, but a panel with caches, parallel `gh` calls and grouped sections is hard to read in them. JavaScriptCore is a system framework.

## Decision

Bundled panels are plain panel folders in the repo (`packages/PercolatorCore/BundledPanels/<name>/`: `panel.json` and a `.js` file), copied into the app's `Contents/Resources/bundled-panels` and mirrored by the daemon into `<home>/bundled-panels` at start. Their `run` is `["percolator-panels", "<name>.js"]`. `percolator-panels` is a JavaScript runner beside the daemon (`PercolatorPanelsKit`, Apple frameworks only): it evaluates the script in a fresh JavaScriptCore context, calls its `render(input)` with the parsed stdin and prints the returned tree as one line. The daemon resolves the bare name `percolator-panels` in any panel's `run[0]` to that runner, never through `PATH`, so a customized copy and a person's own JavaScript panel use it the same way. The host API is small and synchronous: `percolator.run(argv, {stdin})` and `percolator.runAll([argv…])` (in parallel, results in order) run commands as argument lists through `/usr/bin/env`, `percolator.cache.read/write(name, text)` keep plain-named files in the panel's cache folder, and `console` writes to stderr. There are no timers, network or file APIs: a panel reaches the world through commands. `render` may be `async`; its promise must settle by the time the call returns.

Rejected: a compiled Swift helper per panel (not forkable; Customize copies a pointer to a binary); TypeScript (needs a compiler or a runtime that doesn't ship); Rust or Go (compiled, same as Swift); zsh + `jq` (ships, but large panels become unreadable); Python (not on a stock Mac); an asynchronous host API with an event loop (more API to keep stable, no gain for one-shot runs that wait on a few commands); embedding the scripts in the binary as strings (no editor tooling, and Customize would still need them as files).

## Consequences

- Bundled and customized panels are the same files; Reveal Source, Customize and Compare work on real source. A new bundled panel is a new folder; nothing in Swift lists it.
- The host API is versioned with `panelAPI` and stays additive: a removal or a change of meaning needs a new `panelAPI`. Anything a panel needs from outside goes through a command, never a new host function, unless every panel would need it.
- The runner is a panel program like any other: it never reaches the daemon and runs no verb, so the trust model is unchanged. Its script must be inside the panel's folder (absolute paths and `..` out of it are refused, like `run[0]`), so a project panel's approval covers the code it runs.
- Commands the runner starts stay in its process group, so the daemon's timeout and cancel kill them too. Their status reads as a shell's: 127 not found, 126 couldn't start, 128 + n killed by signal n.
- The hardened-runtime runner has no JIT entitlement: JavaScriptCore runs interpreted, which is ample for a one-shot render.
- Typing for authors (a `.d.ts` generated from `PanelSchema`) is a later addition, not part of the contract.
