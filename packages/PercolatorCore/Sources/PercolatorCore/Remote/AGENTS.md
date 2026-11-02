# Remote (daemon listener, pairing, invitations)

Files: `RemoteListener`, `RemoteService`, `DeviceStore`, `HostKeyStore`, `PairingCoordinator`, `ConnectionLimiter`, `RemoteConfigWriter`, `RemoteConfigValidator`, `InterfaceLister`, `InvitationCoordinator`.

## Config / lifecycle
- Config `remote {enabled, bind[], port}` global-only (`config.json`; repo layers ignored with an issue). Off by default; never binds all interfaces implicitly.
- Bind or host-key failure (also at first bind: retries w/ backoff) never stops the local daemon; shows in `remote.status`.
- `remote.configure` (local-only; `RemoteConfigureParams`, all fields optional, only present ones change): validated by `RemoteConfigValidator` (bind = IP literals only; port 1-65535; wildcard bind (`0.0.0.0`, `::`, IPv4-mapped `::ffff:0.0.0.0` any spelling) needs `allInterfaces`; enabling needs ≥1 bind); written by `RemoteConfigWriter` to global `config.json` as plain JSON 0600 keeping other keys (comments lost; unreadable/unparseable file, NaN, non-object `remote` → refused, file untouched); applied live via `RemoteListener.reconfigure`; answers new `RemoteStatus`. Disable or any bind/port change closes remote connections and cancels open invitation (paired devices kept). Host key created lazily on enable, kept when disabled.
- `RemoteStatus.bind/port/bindFailures`: configured bind+port and per-address bind failure reason. `RemoteStatus.hostKey` = public host key base64URL. `RemoteStatus.invitation` (holds secret) and `invitation.result` local-only. `remote.invitationOnly` global-only: uninvited unknown device → `notPaired`.
- `remote.interfaces` (local-only; `InterfaceLister` over `getifaddrs`, labels best-effort). Client calls: `DaemonStore.configureRemote`/`loadInterfaces`.
- `remote.status` event (local-only notice, `RemoteService.publishStatus`: serialized, skipped when equal to last) follows configure, invitation create/cancel/redeem/expiry, pairing notices, listener snapshots.
- `remote/` dir 0700 at startup; secrets written 0600 from creation (`PrivateFile`, temp+rename).

## Connection
- WebSocket (upgrades with `Origin` refused) + Noise handshake. Host key `<home>/remote/host.key`, never replaced (new key unpairs every device).
- `Hello.transport` set by adoption (local socket vs listener), never trusted from client. `Hello.deviceName` → `DeviceName.sanitized` (strips controls, bidi).
- Known device key → straight to Hello. Unknown key = pending: only Hello answered (with `pairing` + code from handshake hash); no events, no other request (`notPaired`); approve/deny/expiry (2 min) sends `pairing.result` (pending result has seq 0 → client must handle before `DaemonStore`) and closes or re-says Hello.
- One pending slot: second unknown device gets `pairingBusy` (a remote can keep it busy; known limitation).
- Pairing notices (`pairing.requested`/`result`) and `remote.status.pendingPairing` local-only (`DaemonServer.forRemote` clears it).
- Paired device = full local authority except `pairing.approve`/`pairing.deny`, `invitation.create`/`invitation.cancel` (so `agent.setSettings`/`project.setAgentDefaults` allowed, `bypassPermissions` included). `device.list`/`device.revoke` work with remote disabled; revoke closes that device's live connections.
- Live state: `Device.connected` (from `DaemonServer.connectedDeviceIDs()`, overlaid by `DeviceStore.listing(connected:)` on returned copies, never stored; a change bumps store revision) fills `device.list` and `devices` event; republished with `remote.status` by `RemoteService.connectionsChanged()` when a connection is admitted/unregistered (not by `stop()`).
- Welcome on remote carries `routes` (`RemoteService.advertisedRoutes()`: current addresses, loopback never, nil while configure moves them).
- Limits: Hello deadline 15 s; before handshake completes transport limited to 1025-byte messages; pending peer frames ≤64 KiB (`DaemonServer.maxPendingFrameSize`); 64 pending upgrades (4/source), 10 handshakes/min/source, 16 pre-auth, 32 adopted.
- Topics: remote connection always gets host-level events, may open `agent.subscribe`/`terminal.subscribe`/`diff.subscribe` only for a session joined with `sub session:<id>` (else `invalidRequest`; `unsub` stops that session's streams before answering). Local connections need no topic (`sub`/`unsub` no-ops). Topics die with connection; `DaemonStore.followSession` re-sends before exposing a new link.
- Slots (#192): paired device may use `slots.subscribe`/`unsubscribe`/`prioritize`/`cancel`; machine-wide, so `slots.subscribe` needs no topic (`RemoteSlotsTests`).

## Pairing code (`PairingCode`, Protocol)
- Handshake carries initiator nonce commitment (`SHA256(n)` in msg 1, `n` in msg 3, checked by responder) so MITM can't grind the hash offline; each end derives the code from its own handshake hash.
- Client shows its own code, pins first-contact host key only after the code matches (or a welcome); mismatch → `RemoteTrustError.pairingCodeMismatch` (permanent, nothing pinned).
- Still 20 bits online: a relay gets one 2^-20 guess per handshake it completes with host (learns host's code before Hello, can drop a miss unseen); bounded only by `ConnectionLimiter` and device hello timeout (#162). Permanent error stops the device retrying into more guesses, not a relay. Invited pairing doesn't use the code.

## Invitations (`InvitationCoordinator`)
- `invitation.create`/`invitation.cancel` local-only; one open at a time; valid 5 min; single use; in memory; tombstones answer reused/expired link with `invitationUsed`/`invitationExpired`.
- Link `percolator://pair?…` (`percolator-dev` Debug); `PairingLink`, `InvitationProofs` in Protocol. Routes only from `InvitationURLs.build`; wildcard binds get routes from `InterfaceLister.addresses()` of own family only (`0.0.0.0` IPv4, `::` IPv6; `RemoteService(interfaceAddresses:)` is the seam). `invitation.create` → `remoteUnavailable` when no address, and while a configure that moves listening addresses (enabled/bind/port) is in progress (an `invitationOnly`-only change doesn't refuse).
- Joiner runs handshake with whoever answers a route (invited msg 1 carries invitation's clear id, never the token, so may reach another key), checks handshake host key against link's before sending anything after it (no Hello until match), sends `Hello.invitation` = `HMAC(token, "percolator-invite/1" ‖ handshakeHash)`.
- `DaemonServer.pendingPairing` checks it before any pairing request: valid → add device, normal welcome, no prompt, pending slot unused; unknown/wrong proof → `invitationInvalid`. Invitation from already-known key ignored.
- PSK binding (#176): joiner runs `Noise_XXpsk0_25519_ChaChaPoly_SHA256` (`SecureTransport(invitation:)`, `InvitedHandshake`) keyed by `InvitationProofs.psk(token:)`. Msg 1 = invitation clear 16-byte id + 80 bytes = 96 (plain XX: 64); responder picks variant by length. Responder asks `InvitationCoordinator.pskLookup(idBytes:)` (never consumes; past `expiresAt` on service clock = expired; tombstones → used/expired; cancelled/unknown/no coordinator = invalid). Refused id gets one unauthenticated cleartext `.control` byte (1 expired, 2 used, 3 invalid; `SecureTransportError.invitationRefused`) before anything else → peer without token never reaches Hello or pending slot.
- Only handshake's `SecureTransport.invitationID` redeems: `Hello.invitation` on plain handshake or for another id = `invitationInvalid`, invitation stays open.
- Client side (`RemoteConnector.reach`) in `packages/PercolatorClient/AGENTS.md`.
