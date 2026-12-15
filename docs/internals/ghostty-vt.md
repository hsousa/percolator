# libghostty-vt (GhosttyVt binary target)

The daemon's terminal engine (ADR 0049). PercolatorCore declares `GhosttyVt` as a `binaryTarget(url:checksum:)`: a
macOS arm64 static xcframework built from a pinned upstream tag and published as a release asset of this repo.
Contributors and CI download it; nobody needs zig unless they bump the pin.

## Pieces

- `scripts/ghostty-vt/pin`: upstream version (`vt-<version>` tag), its commit, and the oldest zig that builds it
  (upstream `build.zig.zon` `minimum_zig_version`).
- `scripts/ghostty-vt/build.sh [--publish]`: fetches the pinned commit, runs `zig build -Demit-lib-vt
  -Demit-xcframework=true -Doptimize=ReleaseFast -Dlib-version-string=<version>`, keeps the macOS slice thinned to
  arm64 as `GhosttyVt.xcframework`, zips it and prints `url:` and `checksum:`. `--publish` uploads the zip to the
  release `deps/ghostty-vt-<version>`: a prerelease, never latest (the update feed follows latest, the beta feed the
  newest `mac/*`). It never replaces an uploaded asset: a published checksum is pinned in `Package.swift`, and the zip
  is not byte-reproducible (timestamps), so every rebuild prints a new checksum. A re-run after publishing refuses. Source, zig caches and output live in `~/Library/Caches/percolator-ghostty-vt`.
- `PercolatorVT` (Core target): the only module importing `GhosttyVt` (`LayeringGuardTests`); `internal import`, never
  re-exported. Core uses its Swift API.
- `VTTerminal` (`PercolatorVT`): the Swift API Core's `TerminalMirror` uses (write returning the PTY replies, resize,
  colours and colour scheme, compression, resident memory, formatter, the attach snapshot `snapshot(historyRows:)`). Options and callbacks go through
  `ghostty_terminal_set`; libghostty prunes scrollback in whole pages, so fewer lines than configured may survive.
- `GhosttyVtSmokeTests` (`PercolatorVTTests`): writes a styled line and reads it back through the formatter; checks
  `ghostty_build_info`'s version and the manifest URL against the pin.
- `THIRD_PARTY_NOTICES.md`: libghostty-vt plus what its archive links statically (simdutf, Highway, Wuffs, uucode's Unicode tables; Wuffs has its own zlib decoder, no zlib code is linked).

## Bumping the pin (within 1.x; a 2.x needs a new ADR)

The weekly `deps-check.sh --issues` opens "Update libghostty-vt to <v>" when upstream tags a newer `vt-X.Y.Z`.

1. Install zig at least upstream's `minimum_zig_version` for the new tag (`brew install zig`).
2. Edit `scripts/ghostty-vt/pin`: `GHOSTTY_VT_VERSION`, `GHOSTTY_VT_COMMIT` (`git ls-remote
   https://github.com/ghostty-org/ghostty 'refs/tags/vt-<v>^{}'`), `GHOSTTY_VT_ZIG`. The script refuses a zig minimum
   that disagrees with upstream's.
3. `scripts/ghostty-vt/build.sh --publish` (about 2 minutes cold).
4. Paste the printed `url:` and `checksum:` into the `GhosttyVt` binary target in `packages/PercolatorCore/Package.swift`.
5. Check upstream's changelog for newly statically linked code: update `THIRD_PARTY_NOTICES.md`.
6. `scripts/test.sh PercolatorCore`: the smoke tests prove the new archive links and reports the pinned version;
   `VTTerminalQueryTests` pin every query answer byte for byte (the library's DA defaults included), and
   `TerminalMirrorTests` replay the #336 fixture streams through the mirror; `TerminalSnapshotFixtureTests` fails when the attach snapshots changed: rerun it with `PERCOLATOR_RECORD_SNAPSHOTS=1` and review the diff of `fixtures/terminal-snapshots.json`. Then `PercolatorUI --filter Terminal` (conformance and the snapshot round trip, `TerminalSnapshotRoundTripTests`).
7. Note the release `percolatord` size change in the commit.

The library's binary snapshot format is outside upstream's ABI promise: it never reaches disk or the wire (ADR 0049),
so a bump needs no data migration.
