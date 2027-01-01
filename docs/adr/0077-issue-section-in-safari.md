# 0077. The issue section in Safari

- Status: Accepted; amends 0073 (the Safari extension's connection) and 0076 (a socket open only while a browser is on)
- Issue: #1710

## Context

Safari takes web extensions only from inside an app, sandboxed, and turns them on only in its own settings. The sandbox refuses a socket in Percolator's home, also with a file exception for its path (tried with a Developer ID signature). Safari starts an extension's native half per message and keeps no helper running, so the Chromium helper's lasting connection has no counterpart.

## Decision

The Mac app holds a Safari web extension: the scripts of ADR 0073 and 0076, with its own background script, and a sandboxed native half. The app and the extension are signed for one app group, and the app listens on a second socket in that group's folder. It answers only the program that satisfies its own extension's designated requirement, with the same questions, answers and links as ADR 0076. A request names every tab's issue and what its page already shows, and waits until that changes, at most 20 seconds; then the scripts ask again. Safari's switch is the only one: Settings shows it and opens Safari's settings, and the app's socket for Safari is open while the app runs.

Rejected: a localhost port (reachable by every page and user of the Mac); messages pushed through `SFSafariApplication` (they can't say that the app is closed, and need a second path for questions); short polling (late, and wakes the Mac for nothing); a switch of ours beside Safari's (two places to turn one thing on); `SFSafariExtensionManager` deciding when the socket is open (it says nothing when the switch changes).

## Consequences

- The app carries the app group entitlement and stays outside the sandbox. The group's folder holds the socket and nothing else: nothing private may move there.
- The group id is in four entitlements files and two xcconfigs; the release script refuses a build where the app and the extension differ.
- What ADR 0076 says of the connection holds here: nothing may be added that changes something or tells more than the page shows.
- The extension is the app's own copy, updated with it, so it is never outdated.
- A build without the team's signature has no Safari connection.
