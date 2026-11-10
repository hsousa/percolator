# 0002. iOS client architecture

- Status: Accepted
- Issue: #23

## Context

- iOS app (#23) is a client with no local daemon: every host is remote (Noise over WebSocket, paired device key). `HostsStore` today requires a local daemon and puts "This Mac" first.
- PercolatorUI's heavy surfaces are AppKit hosts: transcript = NSTableView with hosted SwiftUI cells, composer = TextKit 2 NSTextView. Their logic (`RowHeightEstimator`, `TranscriptItemDiff`, `ComposerTokenText`, `SlashCommandRouter`, …) is platform-free. 25 AppKit files are unguarded, so the package does not build for iOS.
- App-level logic the iOS app also needs (host-scoped registries, notification routing, URL routes, pairing link handling) lives in `apps/mac/Sources` and `apps/mac/Shared`, testable only through the hosted Mac tests.
- Share extension, widgets, App Intents and Live Activities (planned) run in separate processes and need the device identity and host registry. The device Noise key is created once; a new key unpairs every host.
- Daemon owns each session's layout (`layout.apply` only); compact iPhone width cannot show regions side by side; a foldable switches between compact and regular width at runtime.

## Decision

- `apps/ios` (XcodeGen, universal, iPhone-first) depends on Protocol, Client, UI only, never Core or Slots; `LayeringGuardTests` enforces it.
- Platform surfaces get UIKit twins inside PercolatorUI (`#if os(iOS)` files beside the `#if os(macOS)` hosts): UICollectionView transcript, UITextView composer, reusing the shared logic and SwiftUI cells. Every PercolatorUI view either has an iOS twin or is explicitly `#if os(macOS)`; `scripts/test.sh` builds Protocol, Client and UI for `generic/platform=iOS` and fails on breakage.
- Platform-free app logic moves down into PercolatorClient/PercolatorUI (with tests there); both apps are thin shells. `HostsStore` gets a mode without a local daemon; `clientKind: .ios`.
- The iOS client reads the daemon layout and presents it adaptively (compact: one surface switcher over all tabs; regular: main + one side region); it changes it only via `layout.apply`. No per-client layout on the daemon.
- Device identity and host registry live in an App Group (`group.com.butitworks.percolator.ios`, `.ios.debug`) and a shared keychain access group from the first build, `ThisDeviceOnly`. Debug and Release are separate apps (`com.butitworks.percolator.ios`, `.ios.debug`) that pair only with daemons of the same flavor.

Rejected: pure SwiftUI transcript/composer (the Mac left SwiftUI lists for scroll and row-height reasons; token chips and paste get hard); refactor both platforms onto one cross-platform layer first (Mac churn before iOS ships); `apps/shared` source folder (testable only via hosted app tests); iOS-only fixed surfaces ignoring the daemon layout (Mac/agent arrangement lost); per-client layouts on the daemon (wire + schema cost); app-only keychain then migrate (a key change unpairs every host); one app pairing with both flavors (breaks Debug/Release separation).

## Consequences

- Shared-package changes must keep the iOS build green; Mac-only views need an explicit guard.
- Two hosts per heavy surface (AppKit + UIKit) share one logic layer; behavior changes go into the shared logic with tests in the package.
- Mac app code shrinks as logic moves down; the move must keep Mac tests green.
- Extensions can read identity and hosts without migration; the app requires App Group and keychain-sharing entitlements and matching App IDs for every extension.
- No protocol change needed for the iOS MVP beyond what existing wire carries (`ClientKind.ios` already exists).
