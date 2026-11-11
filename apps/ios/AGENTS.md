# iOS app (`apps/ios`)

Design: `docs/adr/0002-ios-client-architecture.md`. Skeleton: target, flavors, scripts (#430) and UI-test harness (#431) land later; each fills its part here.

- Universal, iPhone-first, XcodeGen (`project.yml`). Imports Protocol, Client, UI; never Core/Slots (`LayeringGuardTests` walks every Swift file here + `project.yml`; new app module names go in its `appModuleNames["ios"]`).
- Thin shell: platform-free logic lives in Client/UI with package tests, never here. Views come from PercolatorUI (UIKit twins: `packages/PercolatorUI/AGENTS.md`).
- No local daemon: every host is remote (Noise over WebSocket, paired device key): `HostsStore(registry:identity:deviceName:)` (`clientKind: .ios`, person-chosen name) over `HostStorage.appGroup(...)`, driven by `HostsLifecycle` (scene phase + `NetworkPathMonitor.paths()`) (#428).
- Flavors never share state and pair only with daemons of the same flavor: Debug `com.butitworks.percolator.ios.debug` + App Group `group.com.butitworks.percolator.ios.debug`; Release `com.butitworks.percolator.ios` + `group.com.butitworks.percolator.ios`. Keychain group `$(AppIdentifierPrefix)<flavor app id>`; extension ids `<flavor app id>.{share,widgets,intents}` (registered, #427). Info.plist keys (usage strings, `ITSAppUsesNonExemptEncryption = NO`, no device-name entitlement): `docs/releasing.md` iOS.
- Device identity + host registry in the App Group and a shared keychain access group from the first build, `ThisDeviceOnly` (a new Noise key unpairs every host; the App Group key record makes a missing key throw instead of minting). Every extension needs App Group + keychain-sharing entitlements and a matching App ID.
- Layout: daemon-owned; read and presented adaptively (compact: one surface switcher over all tabs; regular: main + one side region; a foldable switches at runtime); changed only via `layout.apply`. No per-client layout on the daemon.
- UI-test lane: iOS simulator app against a Mac-hosted TestDaemon; never takes the screen: any agent/worktree may run it locally, queued via xcslot. Scoping/run-once rules as `apps/mac/UITests/AGENTS.md`.
