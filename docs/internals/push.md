# Push

ADR 0033. Epic #1123. Daemon storage + wire: #1125; phone registration: #1128; sending + clearing: #1126 (`Notifications/PushSender.swift`); away routing: #1127.

## Sequence

1. Phone pairs with the host (Noise, `Remote/AGENTS.md`).
2. Phone registers with the relay (`POST <relay>/register`, APNs token + app key); the relay answers a random 128-bit device id (+ its own secret, which never reaches a host).
3. Phone makes one AES-256-GCM key per paired host (keychain, this device only).
4. On every connect, and whenever its notification settings change, the phone sends that host `push.register {relay, id, key, kinds, muted}` over the paired link.
5. Host checks and stores it on the device's row (below). `devices` is published when the visible status changes.
6. The host encrypts each notification for each eligible phone (Sending, below) and `POST`s it to `<relay>/send`; once resolved, a sealed clear to `<relay>/clear`. Relay + APNs see ciphertext and hints only.
7. Phone turns a host off: `push.unregister`. Host revokes the device (`device.revoke`): the row and its registration go; the host never pushes to it again. Phone removes the host: it drops the key; anything the host still sends can't be decrypted.

## Checks (`RemoteService.registerPush`)

Order: relay is an https origin (`PushRelay.origin`: scheme https, host, optional port, no user info/path/query/fragment; canonical lowercase, `:443` and trailing `/` dropped) else `invalidRequest`; relay in `push.relays` (`ResolvedConfig.pushRelays`, global config only, read per request; default `["https://push.butitworks.com"]`, `[]` = push off) else `pushRelayNotAllowed` (message names the relay and `push.relays`); id `PushRelay.isDeviceID` (1-128 of `A-Za-z0-9-_`) and key base64 of 32 bytes else `invalidRequest`. Kinds: unknown dropped at decode, duplicates dropped. Any refusal stores nothing; the earlier registration stays.

Who: only a remote connection with an admitted device id (`DaemonServer` arm, `served.deviceID()`). Local connections: `invalidRequest` "only accepted from a paired device". Tool connections: denied by `ToolScope` before the arm.

## Storage (`DeviceStore`)

- Row = `Device` JSON + `"pushRegistration": {relay, id, key (base64), kinds, muted, registeredAt}` (`StoredDevice`). Absent in older rows; a malformed one (missing field, key not 32 bytes) is dropped on load, the device stays. A hand-written `push` status in a row is ignored.
- In memory: `registrations[deviceID]`, never on `Device`. `listing()`/`listing(connected:)` overlay `Device.push = DevicePush(registered: true, kinds, muted)`; `all()` never carries it.
- `registerPush` always saves (refreshes `registeredAt`, whole seconds, store clock); bumps `revision` only when `DevicePush` changes. `unregisterPush` and `remove` drop it; failed saves roll back.
- `pushRegistration(id:)` and `pushRegistrations()` (every registration, read per notification) are the only reads of the key (the sender).
- `forgetPush(id:relayID:)` (relay said 404/410) drops it only while it still names that relay id.

## Sending (`PushSender`, #1126)

- Source: `HostNotifier` subscription, all kinds, `viewing` empty. Never its own policy. The sender also follows the hub (seed = `welcomeState` sessions + projects + seq, then `BrowserService.pendingApprovals()` (after: re-applying a site event is harmless, the reverse order would drop a resolve); overflow → resubscribe + re-seed, then anything now gone/archived/answered resolves) and, per notification, waits until it has applied `hub.lastSeq` (the upsert behind the notification), so names, pending request and needs-you count are at least that fresh.
- Skipped: session unknown or archived; a `waiting` whose approval is no longer the session's first pending request (or a question whose session left `waiting`): answered before it was read; per device: in `connectedDeviceIDs()` (a live remote connection = foreground), `muted`, kind not in `kinds`, `relay` not in `push.relays` now (the iOS app closes every host link on entering background, so a live link is a foreground app), routing gate says not away (`PushRoutingGate`; `AlwaysAwayGate` until #1127).
- Payload (`PercolatorProtocol/PushPayload.swift`, shared with the phone): `PushAlert` JSON `{v:1, hostID, hostName, sessionID, notificationID, kind, title, body, subtitle?, approval?, needsYouCount, sentAt}`. `title`/`body`/`subtitle` = `NotificationText.make` with `hostName` (what the Mac shows for a remote host; the Mac's `NotificationContent` uses the same). `subtitle` only for terminals (source line). `needsYouCount` = non-archived sessions with `firstPendingRequest` or a pending site approval.
- Seal (`PushSeal`): `0x01 || nonce(12) || ciphertext || tag(16)`, AES-256-GCM, random nonce, AAD = relay device id (UTF-8). Base64 ≤ 3072 chars → JSON ≤ 2275 bytes: `PushAlert.fittedJSON` cuts body, then subtitle, then title at characters, ending "…"; nil (not sent) if even empty doesn't fit. A request body stays < 4 KB.
- Request `/send`: `{id, payload, thread, collapse, category, level}`. `thread` = first 32 hex of HMAC-SHA256(key, "thread" || sessionID) (same session → same thread on that phone; other phones differ); `collapse` = same over "collapse" || notificationID. `category` `needsYou` (waiting, browserApproval) else `info`; `level` `time-sensitive` (waiting, browserApproval), `passive` (terminal), else `active`.
- Each relay call is its own task (`launch`), deadline 5 s on `timeoutClock` racing the `PushHTTP` post; `stop()` cancels all. `/send` 404/410 → `RemoteService.forgetPush(device:relayID:)` (+ `devices` published) and the target leaves every record. Other statuses logged only. No retry queue.

## Clearing

- Record per notification id (in memory, ≤ 256, oldest dropped): session, kind, the waiting request id (the approval's, else the first pending), whether the session was unread, the targets (device, relay, relay id, key as pushed).
- Resolves (a state check on each upsert and after every re-seed, never an edge) when: pushed while unread and now read (`markSeen` or a new turn); a waiting record's request is no longer the session's `firstPendingRequest` (no request recorded: status leaves `waiting`); a site record's session has no pending site approval left (`browser.approvalResolved`); a client starts viewing the session (`HostNotifier.observeViewing`, from `subscribe`/`update`); the session is archived, removed, or its project removed.
- Then after `clearDelay` 2 s (injected `clock`; the clear must not overtake the alert), per target one `/clear {id, payload}` sealed `PushClear {v:1, hostID, notificationIDs, needsYouCount}` (count as of sending). Errors ignored, never forget.
- A restart forgets every record: the phone reconciles with the host on connect. `Daemon.stop` stops the sender first, so shutdown's own notifications (held unreads released) never push.

## Phone side (#1128, PercolatorClient `Push/` + `DaemonStore+Push.swift`, iOS `Push/IOSPush.swift`)

- `PushRelayRegistration`: APNs token -> `POST <relay>/register {app: "percolator", provider: "apns", topic, token (hex), sandbox, id?, secret?}` -> `{id, secret}`, kept as JSON under keychain account `push.relay` (shared group, `AfterFirstUnlockThisDeviceOnly`, no sync). Registers when nothing matches the build's target (relay, topic, sandbox), the token changed, or 7 days passed (`run()` sleeps on the injected clock; retries hourly after a failure). Sends the stored id + secret only to the same relay and topic. A failure keeps the stored credentials (`deviceID` still usable) and shows (`relayFailure`); `apnsFailure` until a token arrives. HTTP seam = `PushRelayClient(send:)`; tests and `-UITesting` never reach the live relay (UI tests: stand-in token + relay answering id `ui-test-device`).
- `PushHostKeys`: account `push.key.<host id>`, 32 random bytes, made on first enabled registration, reused; a wrong-length value is replaced. `HostRegistry.remove` deletes it (before the header secrets; a failed headers delete still drops it).
- `PushSettings` (App Group defaults `PercolatorPushSettings`, JSON; missing/unknown fields -> defaults): `enabled` (default on), `groups` (`NotificationKindGroup`: needsYou, finished, limits on; terminal off; every kind in exactly one), `mutedHosts` (host ids; pruned when a host goes).
- `PushCoordinator`: per remote host `DaemonStore.setPush(...)`: `.off` while disabled, `.unknown` (nothing sent) without a relay id or key, else `.on(PushRegisterParams{relay, id, key, kinds, muted})`. Re-applied on any change of settings, relay id, host list or a host's store (`Observations`).
- `DaemonStore+Push`: sent after every `adopt` and on change, chained (newest wins); the same wish isn't re-sent on one link; `.off` sends `push.unregister` once per link (accepted with nothing stored). `pushState`: off / pending / registered / relayRefused(message) (`pushRelayNotAllowed`) / failed(message); a refusal stays shown until the next answer.
- UI: PercolatorUI `PushStatusPresentation` (APNs failed, relay failed, each host state -> text + action), `PushBannerPresentation` (sessions-list banner while enabled and permission denied/banners off or any registration failure). Permission asked when the first host connects or the switch goes on, never at first launch.
