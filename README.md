# Percolator

A native agentic IDE for macOS and iOS. A per-Mac daemon (`percolatord`) owns your projects, sessions (a project root or a git worktree), coding agents, terminals and git; the Mac and iOS apps are thin clients over a framed, encrypted protocol.

> **Status:** early and moving fast. macOS 27+ and iOS 26+ only, no stability guarantees (the wire protocol, on-disk state and settings can change between releases).

## What it does

- Run several coding agents side by side, each in its own session or git worktree, with a transcript, composer, approvals and questions.
- Terminals, a browser and an iOS simulator as tabs next to the agent, which the agent can drive through an MCP server.
- Reach your Macs from your iPhone over Noise-encrypted connections, paired by code or invitation, with push notifications for approvals.

## Requirements

- macOS 27+, Xcode 27 with Swift 6.4, an Apple Silicon Mac.
- For the iOS app: the iOS 27 simulator or a device.

## Build and run

```bash
scripts/build.sh            # Mac app (Debug); --release, --ios
swift run --package-path packages/PercolatorCore percolatord   # the daemon alone
```

Debug builds keep their state in `~/.percolator-dev`, Release builds in `~/.percolator`.

## Tests

```bash
scripts/test.sh                      # all packages and the browser host
scripts/test.sh PercolatorCore --filter Config
scripts/test.sh --mac | --ios        # app-hosted unit tests
scripts/test.sh --ui                 # UI tests; they take over the screen, see apps/mac/UITests/AGENTS.md
```

UI tests run in a macOS VM; setup is in `docs/ui-tests-vm.md`. The browser host (`helpers/browser-host`, Obj-C++/C++20) needs a CEF download: `scripts/browser-host/fetch-cef.sh`.

## Network use and privacy

Percolator has no telemetry. It contacts the update feed, the agent providers' own CLIs, link previews you open, pages you or your agents browse, and, only if you enable push notifications, a push relay.

## Private APIs

The simulator integration uses undocumented system interfaces (CoreSimulator, SimulatorKit, accessibility translation, HID over XPC) and the browser uses the WebKit/Chromium inspector protocols. They can break with any Xcode or macOS update. They are isolated in `PercolatorSimWorkerKit` and the browser host so they can be removed.

## Support

Bugs and feature requests: [GitHub Issues](https://github.com/hsousa/percolator/issues). Anything else: the [support page](https://butitworks.com/percolator/support/). Security reports go privately, never in an issue (below).

## Security

See [SECURITY.md](SECURITY.md) and the [threat model](docs/adr/0007-threat-model.md).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Design decisions are recorded in [docs/adr](docs/adr).

## Licence

MIT, see [LICENSE](LICENSE); third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The name "Percolator" and the app icon and logos in `resources/brand` are not licensed for reuse: a fork must use another name and icon.
