---
title: Remote Macs
description: Use another Mac or your iPhone as a client of a Mac that runs your sessions, and choose which networks it listens on.
sidebar:
  order: 4
covers:
  - apps/mac/Sources/Settings/RemoteAccessSection.swift
  - apps/mac/Sources/Settings/RemoteAccessModel.swift
  - apps/mac/Sources/Settings/PairDeviceSheet.swift
  - apps/mac/Sources/Settings/HostNameSection.swift
  - apps/mac/Sources/Settings/HostsPane.swift
  - apps/mac/Sources/Shell/AddHostSheet.swift
  - apps/mac/Sources/Shell/HostButton.swift
---

Every Mac that runs Percolator hosts its own projects and sessions. You can work on one Mac's sessions from another Mac or from your [iPhone](/percolator/docs/guides/iphone/). The Mac that holds the work is the host. The device you sit at is the client.

Remote access is off by default. A host listens only on the networks you choose.

## Turn on remote access

On the host, open **Settings**, then **Remote**.

1. Turn on **Remote access**.
2. Under **Network**, check the networks the host may listen on.
3. Optionally change the **Port**. The default is 7777.

The pane shows where the host is reachable and how many devices are connected. Changing the networks, the port or turning access off disconnects the devices that are connected, so wait until nobody is mid-session.

:::caution
When you change these settings from a device that is connected to the host, you can cut off your own connection. Only someone at the host can undo it.
:::

## Choose networks

Devices on a checked network can connect. The host remembers a checked network and uses it again when it rejoins.

- **Tailscale** is listed while the Mac has it. Check it to reach the host from anywhere your Tailscale network reaches.
- Each Wi-Fi or Ethernet network the Mac is on is listed with its address range. Check it to allow devices on that network.

You can also set the same thing in the config file under `remote`:

```json
{
  "remote": {
    "enabled": true,
    "networks": ["tailscale", "192.168.1.0/24"],
    "port": 7777
  }
}
```

`enabled` is off by default. `port` defaults to 7777 and must be from 1 to 65535. `networks` takes `tailscale` or an address range such as `192.168.1.0/24`. An entry that is neither is ignored, and so is a range with a prefix of `/0`. `remote` applies only from your global config, not from a project's file.

`bind` is the advanced alternative. It lists exact addresses to listen on and is empty by default. Prefer `networks`: the host watches this Mac's network and listens on its addresses inside those networks, so the listening addresses follow you from the office to home.

:::note
If `bind` holds an any-address such as `0.0.0.0`, turning on Remote access asks "Listen on every network?". Choose Use My Networks, or confirm Listen on Every Network. Prefer checking only the networks you use.
:::

## Pair another device

On the host, in **Settings**, **Remote**, click **Pair a Device…**. A sheet shows a QR code, the pairing link and a countdown. The code is valid for 5 minutes and pairs one device. **New code** makes another. **Copy link** copies the link, which is useful when the QR code is too small to scan.

### Pair another Mac

On the client Mac:

1. Choose **File**, **Add Host…**, or click the host's name at the top of the sidebar and choose **Add Host…**.
2. Keep **Invitation link** selected and paste the link.
3. Check the host name, its addresses and its key, then connect.

You can also open the link directly on the client Mac. Percolator opens **Add Host** with it filled in.

If the host sits behind a proxy with its own address, choose **Address** instead and enter a `ws://` or `wss://` URL. You can add request headers there for a host behind Cloudflare Access. The headers are kept in the Keychain.

### Pair an iPhone

Follow [the iPhone guide](/percolator/docs/guides/iphone/#pair-the-iphone).

## The host picker

The top of the sidebar shows the host you are working on. Click its name to switch hosts, add a [space](/percolator/docs/guides/sessions-and-worktrees/#spaces), open the host's settings, or add and manage hosts. The number beside the name counts the sessions waiting for you on your other hosts, and the menu shows the count for each host.

**Settings**, **Hosts** lists the hosts this Mac connects to. From there you can add, edit and remove hosts. If a host presents a new identity, the list offers **Re-trust…** and you decide whether to accept it.

Settings under **Host** apply to the host you picked in that pane. Choose the host above the list to change another host's settings.

## Name a host

Paired devices show the host's name. Set it under **Settings**, **Remote**, in the name field. Leave it empty to use the Mac's own name. In the config file it is `host.name`.

## How pairing and trust work

- Every connection is encrypted end to end, and each side proves its identity with a key.
- An **invitation** is the QR code or link. It carries the host's key, so the client knows it is talking to the right Mac. You approve nothing on the host, because holding the invitation is the approval. An invitation works once and expires after 5 minutes.
- With **New devices can pair** set to **With an invitation or my approval**, a device without an invitation can ask to pair. The host shows a short code, and you accept the request on the host after checking that both sides show the same code. Set it to **With an invitation only** to refuse every device without an invitation.
- A paired device is you. It can do almost everything you can do at the host, including changing remote access and approving requests. The one exception is shutting the daemon down. Pair only your own devices.
- **Revoke…** next to a device under **Devices** removes it. It loses access immediately and has to pair again.
- Pairing requests that are denied or time out pause that source for a while, so a stranger can't keep asking.

If a client can't reach the host, see [Troubleshooting](/percolator/docs/reference/troubleshooting/).
