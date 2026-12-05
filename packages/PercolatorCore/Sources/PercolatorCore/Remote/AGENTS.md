# Remote (daemon listener, pairing, invitations)

Read `docs/internals/remote.md` before changing config/networks/ports, connection limits, liveness, topics, pairing code, invitations/routes/PSK, or push registrations (+ `docs/internals/push.md`).

## Config / lifecycle
- `remote {enabled, bind[], networks[], port}` global-only (repo layers ignored with an issue). Off by default; never binds all interfaces implicitly. `RemoteNetwork` (Protocol) = THE network rule (ADR 0025), clients too: `tailscale` or canonical CIDR, never `/0`. Bind/host-key failure never stops the local daemon.
- Port 0 is never configuration: `remote.port` outside 1-65535 = unset + issue. Any-port bind only via `RemoteListener(bindsAnyPort:)` (`Daemon(remoteAnyPort:)`, `RemoteAnyPortSwitch`, Debug only); `RemoteStatus.port` stays the configured port.
- `remote.configure` (paired devices too): `RemoteConfigValidator` (wildcard bind in any spelling needs `allInterfaces`; enabling needs >= 1 bind or network); `RemoteConfigWriter` edits `remote.*` in global `config.json` via one `ConfigFileEditor` write under `GlobalConfigWrites`; disable or bind/networks/port change closes remote connections and cancels the open invitation; paired devices kept. A network path change only rebinds the difference, never closes connections. Host key created lazily, kept when disabled.
- `remote.invitationOnly` global-only: uninvited unknown device -> `notPaired`.
- `RemoteStatus.invitation` holds the secret: stripped (`DaemonServer.hidesInvitation`, answers + event) for tools always, and for local connections not ticket-verified while the person-only gate is on; `invitation.create`'s answer keeps it.

## Connection
- WebSocket (upgrade with `Origin` refused) + Noise. Host key `<home>/remote/host.key`, never replaced (new key unpairs every device). `remote/` dir 0700, secrets 0600 from creation (`PrivateFile`).
- Link lifecycle (`LinkTrace`) and `project.upserted` log at notice: a new close path records its `LinkTrace.End` before cancelling; read `docs/internals/daemon-logs.md`.
- `Hello.transport` set by adoption, never trusted from client; `Hello.deviceName` -> `DeviceName.sanitized`.
- Unknown key = pending: only Hello answered; every other request `notPaired`; one pending slot (`pairingBusy`); approve/deny/expiry (2 min) sends `pairing.result`. Throttle (`PairingCoordinator`): a source denied/expired/dropped gets `pairingPaused` for 5 min (approve never pauses).
- Local-only: `daemon.stopping`, `browser.viewer`, native-UI events (`DaemonServer.isLocalOnly`, `ToolScope.admits`); `BrowserTab.contextID` stripped for remote and tool connections everywhere (`DaemonServer.withoutBrowserContext`); `daemon.shutdown` refused from remote.
- A new per-connection event rewrite goes into `DaemonServer.eventFrame`, never a shared form.
- Paired device = the person (ADR 0005, `Person/AGENTS.md`): full local authority except `daemon.shutdown` (pairing approve/deny, invitations, `remote.configure`, `agent.setSettings` incl. `bypassPermissions`, `host.setSetting`, `slots.*`, `notifications.subscribe` all allowed). `device.list`/`revoke` work with remote disabled; revoke closes that device's connections.
- `Device.connected` / `Device.isCurrent` are overlays on returned copies (`DeviceStore.listing`, `DaemonServer.markCurrent`), never stored; `Device.push` is overlaid from the row's registration. `Device.kind` = latest `Hello.clientKind`, stored at pairing. Welcome `routes` never include loopback.
- Pre-auth limits (Hello deadline, unadmitted payload/buffer caps, per-source and global handshake caps by `PeerAddress.rateKey`, `ConnectionLimiter`, `TimedSends`) protect the unauthenticated surface: never loosen; numbers in internals.
- Liveness: accepted transports ping and end `silent` after 2 quiet intervals (`Protocol/AGENTS.md`); `client.activity` `background` drops the device from `foregroundDeviceIDs()` (push).
- Topics: remote connections get host-level events always, and `agent|terminal|diff|files|ports.subscribe` only after `sub session:<id>` (else `notSubscribed`); one-shot `files.list/read/search`, `diff.file` need none; `preview.open`, `diff.blob`, `diff.commit`, `diff.file` with `commit`, `editor.open|edit`, `attachment.begin|read|derive|finish`, browser media attach/detach need the session topic (`editor.close`, `attachment.cancel` never refused; details in internals; a new session-scoped request needs a topic check). Remote `browser.input` must carry `remote` and no `args`. `slots.subscribe|follow`, `notifications.subscribe` are host-level. Client side: `packages/PercolatorClient/AGENTS.md`.

## Pairing code (`PairingCode`, Protocol)
- Initiator nonce commitment stops offline grinding; client pins a first-contact host key only after the code matches. Still 20 bits online: bounded by `ConnectionLimiter`'s global unknown-key cap (30/min) + hello timeout; never relax. Invited pairing skips the code.

## Invitations (`InvitationCoordinator`)
- `invitation.create`/`cancel` (paired devices too); one open at a time, 5 min, single use, memory only; `remoteUnavailable` with no address or while a configure moves addresses.
- Routes (link + welcome) only from `InvitationURLs.build`, <= 8 (= `PairingLink.maxURLs` = `HostRegistry.maxRoutes`); `InterfaceLister.list` never lists virtual interfaces.
- Joiner checks the handshake host key against the link's before any Hello; `Hello.invitation` = `HMAC(token, "percolator-invite/1" || handshakeHash)`, checked first in `DaemonServer.pendingPairing`, else `invitationInvalid`; an already-known key's invitation is ignored.
- PSK: `Noise_XXpsk0` (`InvitedHandshake`), keyed by `InvitationProofs.psk(token:)`; `pskLookup` never consumes; only the handshake's `invitationID` redeems (`Hello.invitation` on a plain handshake or other id = `invitationInvalid`, invitation stays open).

## Push registrations (ADR 0033)
- `push.register`/`unregister`: remote connection's device only (local -> `invalidRequest`, tools denied); idempotent. Relay must pass `PushRelay.origin` (THE https-origin rule) and global-only `push.relays` (read per request) else `pushRelayNotAllowed`; refused = nothing stored.
- Stored in the device row (`pushRegistration`): the key and relay id never leave the daemon; wire carries `Device.push` only. Revoke, unregister and relay 404/410 (`forgetPush`) drop it. `push.test` person + paired devices, tools denied; sending in `Notifications/AGENTS.md`.
