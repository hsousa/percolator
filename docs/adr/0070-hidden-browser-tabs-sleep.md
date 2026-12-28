# 0070. Hidden browser tabs sleep: the daemon closes the page and keeps the tab

- Status: Accepted
- Issue: #1666

## Context

A project's workspace is permanent (0067), so its browser tabs pile up. Every open tab is a Chromium page with its own processes, usually 100 to 500 MB, and the host refuses a tab past its limit. Chromium's own tab discarding belongs to the Chrome browser layer, which the embedded host doesn't have. CEF can read a browser's history but offers no way to put it back into a new one. A page closed at the wrong time loses what the person typed, a form's result, or work an agent is doing.

## Decision

The daemon puts a hidden tab to sleep by destroying its host tab and keeping the `BrowserTab` with its title, icon, appearance and notes, marked `asleep`. The next request that needs the page makes the host tab again: a client showing it, or an agent using it. An agent's page wakes under the agent's rules, whoever wakes it. One set of rules in the daemon decides (`BrowserSleepPolicy`), least recently viewed first: more than 8 loaded tabs, over 2 GB in page processes (hidden 5 minutes), macOS memory pressure, or hidden for 4 hours. A tab stays awake while any client shows it, for 30 minutes after an agent's last action, with an inspector or prompt open, while it plays sound, with unsent input, on a form's result, on a localhost page except under memory pressure, and with Keep Awake on. A failed or slow check means it stays awake. If nothing can sleep, tabs load up to the host's limit of 16, then opening fails as before. One host setting turns it off.

Back and Forward are saved per tab in the daemon's database (at most 50 addresses, form results left out) and handed to the host with the new tab. The host keeps the saved entries around Chromium's own and loads a saved address when a step passes the live ones. The last picture of a page is kept in memory only and shown while the page loads.

Rejected: a tab limit without sleep (the person closes tabs by hand); freezing pages (the memory stays used); Chromium session state files (CEF can't import them); replaying the history by loading every address (slow, and visits pages nobody asked for); rules in each client (clients disagree about what is hidden); saving pictures to disk (page content is private).

## Consequences

- A woken page loads again: scroll position and script state are gone. Sound the page's own elements can't explain (another site's frame, Web Audio) keeps the tab awake until it moves to another page, because nothing says when it ends. Downloads and silent calls are not detected; Keep Awake covers them.
- Saved addresses are private browsing history: they stay in the daemon's database, never go to a client or a log, and go with their tab.
- Every new way of using a host tab must count as a use (`perform`, `touch`), or the tab can sleep under it.
- Nothing may be awaited between the last check and the tab's end.
- New work a page can lose needs a flag in `sleep.check`.
