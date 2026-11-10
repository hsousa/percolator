# scripts

- `test.sh`: lanes = each package, `BrowserHost` (`--host` = `browser-host/test.sh`, weight 1), `--mac` (weight 1), `--ui` (local weight 2; lanes: `apps/mac/UITests/AGENTS.md`). Protocol/Client/UI lanes also build `generic/platform=iOS` in the same ticket (`test-package.sh`); failure fails the run; skipped when extra args (`--filter`) are given.
- Run caps, `test-vm.sh` limits, hang reports (VM lane too): `packages/PercolatorSlots/AGENTS.md` Watchdog.
- `scripts/xcslot` shim: `xcslot` on PATH, else builds `packages/PercolatorSlots`. `install-xcslot.sh`: `~/.local/bin` (`--shims`: also user-level `xcodebuild`/`swift` shims).
- `diff-coverage.sh <pkg>`: changed lines vs merge-base `origin/main` incl. working tree; full package run instrumented via `-Xswiftc` flags; lcov export queued (`coverage <pkg>`, 10m cap), peak RSS < 100 MB (#411). Tests: `tests/test-diff-coverage.sh`. Never `swift test --enable-code-coverage` (`test.sh` refuses): SwiftPM's own JSON export of PercolatorUI passes 5 GB in 3 s, unbounded.
