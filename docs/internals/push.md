# Push

ADR 0033. Epic #1123. Daemon storage + wire: #1125; phone registration: #1128; sending is a later issue.

## Sequence

1. Phone pairs with the host (Noise, `Remote/AGENTS.md`).
2. Phone registers with the relay (`POST <relay>/register`, APNs token + app key); the relay answers a random 128-bit device id (+ its own secret, which never reaches a host).
3. Phone makes one AES-256-GCM key per paired host (keychain, this device only).
4. On every connect, and whenever its notification settings change, the phone sends that host `push.register {relay, id, key, kinds, muted}` over the paired link.
5. Host checks and stores it on the device's row (below). `devices` is published when the visible status changes.
6. Later (sender issue): the host encrypts a payload with the key (AAD = relay device id) and `POST`s it to `<relay>/send` with the id. Relay + APNs see ciphertext and hints only.
7. Phone turns a host off: `push.unregister`. Host revokes the device (`device.revoke`): the row and its registration go; the host never pushes to it again. Phone removes the host: it drops the key; anything the host still sends can't be decrypted.

## Checks (`RemoteService.registerPush`)

Order: relay is an https origin (`PushRelay.origin`: scheme https, host, optional port, no user info/path/query/fragment; canonical lowercase, `:443` and trailing `/` dropped) else `invalidRequest`; relay in `push.relays` (`ResolvedConfig.pushRelays`, global config only, read per request; default `["https://push.butitworks.com"]`, `[]` = push off) else `pushRelayNotAllowed` (message names the relay and `push.relays`); id `PushRelay.isDeviceID` (1-128 of `A-Za-z0-9-_`) and key base64 of 32 bytes else `invalidRequest`. Kinds: unknown dropped at decode, duplicates dropped. Any refusal stores nothing; the earlier registration stays.

Who: only a remote connection with an admitted device id (`DaemonServer` arm, `served.deviceID()`). Local connections: `invalidRequest` "only accepted from a paired device". Tool connections: denied by `ToolScope` before the arm.

## Storage (`DeviceStore`)

- Row = `Device` JSON + `"pushRegistration": {relay, id, key (base64), kinds, muted, registeredAt}` (`StoredDevice`). Absent in older rows; a malformed one (missing field, key not 32 bytes) is dropped on load, the device stays. A hand-written `push` status in a row is ignored.
- In memory: `registrations[deviceID]`, never on `Device`. `listing()`/`listing(connected:)` overlay `Device.push = DevicePush(registered: true, kinds, muted)`; `all()` never carries it.
- `registerPush` always saves (refreshes `registeredAt`, whole seconds, store clock); bumps `revision` only when `DevicePush` changes. `unregisterPush` and `remove` drop it; failed saves roll back.
- `pushRegistration(id:)` is the only read of the key (for the sender).

## Phone side (#1128, PercolatorClient `Push/` + `DaemonStore+Push.swift`, iOS `Push/IOSPush.swift`)

- `PushRelayRegistration`: APNs token -> `POST <relay>/register {app: "percolator", provider: "apns", topic, token (hex), sandbox, id?, secret?}` -> `{id, secret}`, kept as JSON under keychain account `push.relay` (shared group, `AfterFirstUnlockThisDeviceOnly`, no sync). Registers when nothing matches the build's target (relay, topic, sandbox), the token changed, or 7 days passed (`run()` sleeps on the injected clock; retries hourly after a failure). Sends the stored id + secret only to the same relay and topic. A failure keeps the stored credentials (`deviceID` still usable) and shows (`relayFailure`); `apnsFailure` until a token arrives. HTTP seam = `PushRelayClient(send:)`; tests and `-UITesting` never reach the live relay (UI tests: stand-in token + relay answering id `ui-test-device`).
- `PushHostKeys`: account `push.key.<host id>`, 32 random bytes, made on first enabled registration, reused; a wrong-length value is replaced. `HostRegistry.remove` deletes it (before the header secrets; a failed headers delete still drops it).
- `PushSettings` (App Group defaults `PercolatorPushSettings`, JSON; missing/unknown fields -> defaults): `enabled` (default on), `groups` (`NotificationKindGroup`: needsYou, finished, limits on; terminal off; every kind in exactly one), `mutedHosts` (host ids; pruned when a host goes).
- `PushCoordinator`: per remote host `DaemonStore.setPush(...)`: `.off` while disabled, `.unknown` (nothing sent) without a relay id or key, else `.on(PushRegisterParams{relay, id, key, kinds, muted})`. Re-applied on any change of settings, relay id, host list or a host's store (`Observations`).
- `DaemonStore+Push`: sent after every `adopt` and on change, chained (newest wins); the same wish isn't re-sent on one link; `.off` sends `push.unregister` once per link (accepted with nothing stored). `pushState`: off / pending / registered / relayRefused(message) (`pushRelayNotAllowed`) / failed(message); a refusal stays shown until the next answer.
- UI: PercolatorUI `PushStatusPresentation` (APNs failed, relay failed, each host state -> text + action), `PushBannerPresentation` (sessions-list banner while enabled and permission denied/banners off or any registration failure). Permission asked when the first host connects or the switch goes on, never at first launch.
