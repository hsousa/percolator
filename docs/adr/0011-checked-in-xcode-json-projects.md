# 0011. Checked-in Xcode JSON projects replace XcodeGen

- Status: Accepted
- Issue: #574

## Context

Both apps' Xcode projects are generated: `apps/{mac,ios}/project.yml` through XcodeGen in `build.sh`, `test.sh`, `release.sh`; `*.xcodeproj` is gitignored. XcodeGen existed because `project.pbxproj` was unreadable and conflict-prone. Its cost: a build dependency (also in the VM golden image), and an explicit file list: a new source or test file not regenerated is silently not built (its tests silently not run).

Xcode 27.2 writes `project.xcproj` (JSON5, inside the `.xcodeproj` bundle, replacing `project.pbxproj`); Xcode 27.0+ reads it (the VM image's Xcode 27.0 included). Schemes stay `xcshareddata/xcschemes/*.xcscheme`. Format goals: one UI edit = one diff hunk, files reference their targets (no ordered member lists). `xcodebuild -convert-project "Xcode Project"` converts on the command line. Apple's `apple/xcode-project-format` (Apache-2.0, 0.1.0) is Xcode's own encoder/decoder and ships the canonical printer `xcprojformatter`.

Spike (#574): every `project.yml` construct maps (local + remote packages, SwiftLint build-tool plugin, script phases with output paths, `[config=…]` settings, test hosts, entitlements, target dependency without embed). A hand-written `{ "kind": "folder", "path": "Sources", "target-membership": ["Percolator"] }` (synchronized folder) built the full Debug Mac app via xcslot, helpers embedded. Xcode keeps no comments: the schema has no comment field, so a save drops them.

## Decision

Check in `apps/mac/Percolator.xcodeproj` and `apps/ios/PercolatorIOS.xcodeproj` in the JSON format and remove XcodeGen from scripts, tests, docs and the VM image. Files join targets through synchronized folders (`Sources`, `MenuBar`, `Shared`, `Tests`, `UITests`, …); non-source files (AGENTS.md, CLAUDE.md, `.swiftlint.yml`, Info.plist) are excluded by `membership-exceptions`. Build settings live in commented xcconfig files per app: `Config/Project.xcconfig` (shared) plus one per target, flavor values as `[config=Debug|Release]` conditionals; `project.xcproj` only references them. Rationale for build phases and dependencies (not expressible in xcconfig) lives in the app's AGENTS.md. Committed Info.plists are the source of their keys.

A separate SwiftPM package `tools/ProjectFormatCheck` (dependency `apple/xcode-project-format`, `exact: 0.1.0`, the only place it is used) runs as its own `test.sh` lane: each `project.xcproj` must decode and re-encode byte-identically (canonical form, so hand edits don't drift from what Xcode writes) and reference only the Protocol, Client and UI packages (moved from `LayeringGuardTests`, which keeps the Swift-import checks).

Rejected: keep XcodeGen (keeps the dependency and the silent-missing-file trap; YAML comments were its only remaining edge); explicit groups (~800-line Mac file, every new file a project edit and merge risk); settings inline in `project.xcproj` (rationale comments lost); guard in PercolatorUI tests (unrelated tooling in a product package) or no guard (hand edits drift, churn on the next Xcode save).

## Consequences

- New source/test files need no project edit; new targets, phases, packages or settings are edits to `project.xcproj` / the xcconfigs, kept canonical by the guard.
- Minimum Xcode to write the projects is 27.2 (27.0 reads them).
- Comments in `project.xcproj` are not allowed (Xcode drops them): rationale goes in xcconfig comments or AGENTS.md.
- `release.sh` reads `SUPublicEDKey` from the Mac app target's xcconfig.
- A third-party test dependency at 0.1.0: a format change in a newer Xcode may need the pin bumped (guard failure, not a build failure).
