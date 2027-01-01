# 0076. The issue section in every Chromium browser

- Status: Accepted; amends 0073 (which named Helium only); amended by 0077 (Safari, whose socket needs no switch)
- Issue: #1709

## Context

ADR 0073 puts Percolator's section into GitHub's issue pages, in other browsers through an extension and a signed native messaging helper. It planned Helium. Helium is Chromium: the same extension and helper work in Chrome, Brave, Edge, Vivaldi and Arc, and what differs per browser is the folder it reads native messaging hosts from and who signs it.

Any program of the person's can start the helper or open a socket in their home. Names of sessions, branches and outcomes are the only thing behind it.

## Decision

One unpacked extension for every Chromium browser, shipped in the Mac app and loaded by hand. It runs on github.com only, its one permission is `nativeMessaging`, and its ID is fixed by a public key in its manifest (one for Debug, one for Release). The browser starts `percolator-issue-link`, which answers only our extension's origin and only a parent signed as a browser in `ChromiumBrowser.all`. The helper talks to the app, never to the daemon, over a socket in Percolator's home; the app accepts only a peer that satisfies the designated requirement of its own helper. The one question is "which session has this issue address?"; the answer is the section's state and a link, which the browser opens and the app resolves over every host. A browser is off until the person turns it on in Settings, which writes one registration file into that browser's folder; off removes it and ends its connection. The socket is open only while a browser is on.

Rejected: a store listing (a review per release, and the extension must match the app's version); a localhost port (reachable by every page and user of the Mac); the daemon answering (it knows one host, and a browser must never become one of its clients); the running browser's code instead of its file on disk (browsers replace themselves while they run, and the check then fails until they restart); Chromium itself (no stable signature); registering every installed browser at launch (writes into other apps' folders nobody asked for).

## Consequences

- The signature checks keep other programs from asking by accident or with little effort. They are no boundary against malware running as the person: it can load code into a browser, or start one with its own extension. So nothing may be added to the connection that changes something, or that tells more than the page already shows.
- The keys' private halves were thrown away: an unpacked extension needs only the public one. A store listing would bring its own ID, to be added beside these.
- A new browser is an entry in `ChromiumBrowser.all`, its team and folder checked against the browser itself. Brave reads Chrome's folder, so both share a switch.
- The extension keeps running an older copy until it is reloaded. The app knows its version by a hash of the files and says so in the page and in Settings.
- Session links now open sessions of every host the app knows, and `percolator://issue?url=…` is open to any page, as links are: it shows a session or an unsent New Session, nothing more.
