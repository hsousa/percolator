# 0066. Sessions remember the work item they were started on

- Status: Accepted; rejection of injected buttons superseded by 0073
- Issue: #1435

## Context

People start sessions on issues they read in a browser tab: GitHub now, Linear, Jira, GitLab and Forejo next. Percolator should offer Start Session there, and go to the existing session when the item already has one, on every client of the host. Nothing on a session says what it is about: its name and branch are generated and change. Trackers differ in address formats, accounts and APIs, and one issue has several addresses (a GitHub Project's side panel names it in a query item). Many sessions start by hand with a first message such as `/ptr:issue 1435`.

## Decision

A session carries an optional work item: the tracker, a normalised key that is equal for every address of the same issue, its display reference and its canonical URL. It is set once, at creation, by the daemon: from the `session.create` request, else from the first prompt when that prompt is about one item. It is stored with the session and published to clients, which find an item's session by comparing keys among the host's unarchived sessions.

Addresses are recognised by one pure function in PercolatorProtocol, used by the daemon and both apps, with one table entry per tracker. Recognition reads only the address: no account, network call or page content.

Rejected: matching by session name or branch (generated, renamed by people and agents); a separate item-to-sessions table (a second source to keep in step with archiving and removal); a recogniser per client or only in the daemon (rules would drift, or every address change would need a request); buttons injected into pages (break with each site's redesign, one per site); requiring tracker accounts (most of the value needs none); the GitHub Project board panel (copies GitHub's filters, sorting and grouping for one tracker).

## Consequences

- A new tracker is a table entry with its tests, not a wire change: the tracker is an open string, and an unknown one still compares by key.
- The key is persisted: changing how a tracker's key is normalised orphans the sessions stored under the old one.
- A session has at most one item, and it doesn't follow what the session turns into later. Sessions created before the field have none.
- The item is a label, never authority: it starts nothing, and its parts are validated before they reach `gh` or any command.
- Two sessions on one item remain possible (New Session by hand); clients show the most recently active.
