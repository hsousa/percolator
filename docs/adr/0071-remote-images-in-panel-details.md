# 0071. Panel details load remote images from hosts the person allowed

- Status: Accepted; amends 0007 for panel details
- Issue: #1663

## Context

ADR 0007 says Markdown never fetches a remote resource without a click, because the text comes from other people: an image that loads by itself tells its host the reader's IP address and when they read it. Issue bodies shown by panels (ADR 0050) are full of screenshots, which are links today (#1659). Private screenshots need a login: GitHub answers 404 to an anonymous request for one, 200 with `gh`'s login, and signs the addresses in its rendered HTML for 5 minutes only. GitHub also stores pasted screenshots as `<img>` tags, not only as Markdown images.

## Decision

**Permission.** A remote image in a panel detail loads only after the person allowed its host for that panel, with one click, remembered. Until then a placeholder stands in its place. The match is on the exact host. Allowed hosts are rows in the daemon database per panel and scope (the host's panels, or a project), changed only by the person, listed with Remove in the panel's settings, and forgotten by a restored backup. No repo file, panel or agent can add one. No list of hosts is built in. Transcripts and file previews keep ADR 0007's rule: links only.

**Fetch.** The daemon fetches, never the app, over a session with no cookies and no URL cache. https only; the address and every redirect (3 at most) must pass `AddressPolicy`, so private, loopback and LAN addresses are refused, also when a panel supplied them. An allowed host may redirect to any public host. Size, time and dimensions are capped. The type is judged by the bytes: PNG, JPEG, WebP, HEIC and GIF; never SVG, a document that can name other addresses. Still pictures are shrunk before they are sent. Results live in bounded memory in the daemon and the app, never on disk.

**Logins.** A panel that declares it in `panel.json` is run with an `image` event when an image from an allowed host is about to be fetched, and may answer with another address and request headers. Headers go only to the host of the address they came with, are dropped when a redirect changes the host and don't come back, and are never stored, logged or sent to a client. The daemon and the renderer hold no provider-specific code.

**Drawing.** `<img>` is read for `src`, `alt`, `width` and `height` in panel Markdown only; all other HTML stays text. No HTML engine is involved.

Rejected: loading by itself (any commenter learns the IP address and reading time); permission per panel (the same leak after one click); a click per image (every screenshot costs one); hosts in config files (agents write them); signed addresses in the tree (GitHub's expire in 5 minutes, and trackers that need a header don't fit); token commands in `panel.json` (a credential format in the manifest); permission for each redirect host (GitHub's storage host would ask again); a disk cache (private screenshots at rest, cleaned up by many paths).

## Consequences

- Allowing a host trusts it with the reader's IP address and reading time, and with where it redirects.
- Accepted: DNS rebinding between the address check and the connection, as for link previews.
- Images on a tracker inside a private network never show.
- A panel's program already runs with the person's privileges, so the `image` event gives it no new reach; the text it draws gains none either, since headers never follow an address to another host.
- A new surface that wants remote images needs its own decision about permission; it reuses the fetch, never a second one.
- Image requests and permission changes are never open to tool connections.
