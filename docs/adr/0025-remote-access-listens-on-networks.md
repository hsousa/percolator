# 0025. Remote access listens on allowed networks

- Status: Accepted
- Issue: #967 (epic #965)

## Context

Remote access was configured by bind addresses. A laptop's addresses change with every Wi-Fi network and DHCP lease, so a stored address stopped matching and remote access stopped listening until the person picked a new one. The only setting that survived a network change was All Networks, which also listens on public Wi-Fi. The person thinks in networks ("home Wi-Fi", "Tailscale"), not addresses.

## Decision

`remote.networks` lists what remote access may listen on: `tailscale` or a subnet in CIDR form, remembered by subnet. It is unioned with `remote.bind`, which stays for hand-edited configs. The daemon binds every non-loopback interface address inside a listed network (Tailscale by interface kind). It resolves them again when the Mac's network path changes, after 2 s of quiet. That rebind never closes connections. A settings change still does. A catch-all subnet (`/0`) is refused. The first enable with nothing configured takes Tailscale plus the current Wi-Fi/Ethernet IPv4 subnets, and is refused when there are none. These defaults are resolved before the person-only gate, so they need the person. Settings > Remote shows a checklist:
- the current networks;
- remembered networks this Mac isn't on, marked "Not connected";
- a hand-edited bind, as Custom.

All Networks is gone from the UI. `RemoteNetwork` in Protocol is the one rule for canonical form and containment, used by both the daemon and the clients.

Rejected:
- Keep address binds and re-pick the best address on change: silently moves to networks the person never chose.
- Listen on all interfaces and filter by peer address: the port is open on public networks, and filtering happens after accept.
- Remember networks by SSID: not visible for Ethernet or VPNs, needs location permission on macOS, and is spoofable.
- IPv6 default subnets: privacy and SLAAC prefixes rotate, so a remembered one goes stale.

## Consequences

- A network change briefly leaves no listener on the old network. Devices reconnect through their routes.
- Two different networks that share a private subnet (two homes on 192.168.1.0/24) count as the same network.
- Older daemons ignore `remote.networks`. A config written by a new daemon with only networks reads as "enabled, nothing bound" there and is reported as an issue.
