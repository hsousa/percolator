# 0033. iOS push through a shared, end-to-end encrypted relay

- Status: Accepted
- Issue: #1123 (supersedes the open questions of #281 and #387)

## Context

Host notifications (#177) reach only connected clients. A backgrounded or killed iPhone hears nothing, and a self-hosted daemon can't push to it: APNs needs the app team's auth key, which can't ship in every daemon. Hosts are often headless; the person works at a Mac client or away from all of them. A connected Mac app already shows notifications, so it doesn't need APNs. Cloudflare's free plan (Workers, D1, rate-limit bindings, cron) covers a personal app's volume (~100k requests a day), and the `butitworks.com` zone is already on Cloudflare.

## Decision

**Relay.** One relay, `https://push.butitworks.com`, a TypeScript Worker + D1 in its own repo (`hsousa/push-relay`), shared by any app of ours. A checked-in app registry maps an app key to its allowed APNs topics (and later an FCM project); device rows carry `app, provider, token, topic, sandbox`. Routes `/register`, `/unregister`, `/send`, `/clear`; everything else refused. The relay generates every device id (128-bit random) and its secret; it never deletes or replaces a row by token alone. Hosts are not authenticated: anyone holding a device id can send to it, under a per-device rate limit. The id reaches a host only over the paired Noise link. Unused devices are forgotten after 60 days.

**End-to-end encryption.** The phone makes one AES-256-GCM key per paired host (keychain, this device only, never backed up) and sends `push.register {relay, id, key, kinds, muted}` to that host on every connect. The host encrypts a payload holding the display text, ids, kind and its needs-you count; AAD = the relay device id. The relay and Apple see only the ciphertext plus hints: keyed-hash thread and collapse tags (unique per phone), a category from the app's allowlist, and an interruption level. The phone's notification service extension decrypts and shows; it shows nothing it can't decrypt or that is over an hour old. A host sends only to https origins in its `push.relays` config (default the relay above). Revoking a device on the host, or removing the host on the phone, ends that host's pushes.

**Routing.** A host pushes to a registered phone only when the phone has no foreground connection, the kind is enabled and the host not muted on the phone, and the person is away: no connected Mac client has reported input within `push.awayAfterMinutes` (default 2) while unlocked; a locked screen counts as away at once for needs-you kinds (`push.lockCountsAsAway`); a Mac client that can't show notifications counts as away; the phone coming to the foreground counts as using the phone. Mac clients report coarse activity (`active|idle|locked`) to each connected host; it stays in daemon memory. When a pushed notification resolves, the host sends an encrypted silent clear. Delivery is best effort: no retry queue; the phone reconciles with each host when it next connects.

Rejected: an APNs key in every daemon (key distribution; anyone with a build could push to every user); per-host signing of sends (the relay would track host keys on every pair and revoke; encrypted payloads make a leaked id worth only junk); one key per phone (any host could forge another host's notifications); ids-only payloads (the lock screen couldn't say anything useful while the host is unreachable); pushing whenever the phone isn't connected (buzzes the phone while the person sits at a Mac); pushing everything and deduping on the phone (traffic and quota); reading the host Mac's own idle state (wrong for headless hosts); Mac APNs (connected Macs already notify); App Attest at registration (not needed while the app is personal); a Percolator-only relay in this repo (other apps will use it).

## Consequences

- Percolator's first cloud dependency. If the relay is down or out of quota, pushes stop; connected notifications and the reconcile on connect still work.
- The relay is app-neutral: a new app = a registry entry (+ its team's key); Android = an FCM provider behind the same interface, no route change.
- Live Activities (#445) are the one planned plaintext path: Apple renders their content, so their updates can't be encrypted. They stay opt-in and say so.
- New wire (`push.register`, `push.unregister`, `client.activity`, push status) and optional device fields; `ProtocolVersion` bumps, no breaking migration.
- Invariants for `Remote/AGENTS.md` and `Notifications/AGENTS.md`: a phone's push key never leaves the daemon (never in `device.list` or events); the push sender is a `HostNotifier` subscriber (`NotificationPolicy` stays the only source of what's notifiable); a host sends only to allowlisted relays; activity state is never stored or sent off the host.
- Self-hosters with their own Apple team run their own relay and app build and add the relay to `push.relays`.
