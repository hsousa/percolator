# 0073. Percolator adds a section to issue pages

- Status: Accepted; amends 0066; amended by 0074 (narrow pages) and 0076 (all Chromium browsers)
- Issue: #1705

## Context

The part of issue tracking that belongs to Percolator is turning an issue into a session and seeing where that session stands. Trackers do the rest (lists, boards, filters, editing) and keep changing it. My issues grew towards a copy of GitHub Projects, and #1702 planned built-in tabs over a synced cache. Orca, which did build that per tracker, carries about 100,000 lines for it, refuses views over 500 items, and its open requests are GitHub's own features. GitHub's API also leaves things out (a view's grouping by Type, #1657).

ADR 0066 offers Start Session beside the address and rejected buttons injected into pages: they break with a site's redesign, one per site. ADR 0069 rejected an overlay in the page for notes: the page can break it, read typed text and imitate it. People also read issues in other browsers, where Percolator has no address bar to add to.

## Decision

Percolator adds a section to a tracker's own issue view, at the top of the sidebar: the session's name, status, branch and reported outcome with Show Session, or Start Session, which opens New Session filled in. GitHub first: the issue's page and a project's side panel. It is one set of scripts (a small one per site that finds the position, a shared one that draws the section) behind a connection that differs per browser: the browser host adds them in Percolator's browser, a Chromium extension with a signed native messaging helper in Helium, a Safari web extension in the Mac app. Percolator's browser shows the sessions of the host that runs the tab; the extensions ask the app, which knows every host.

The scripts run in an isolated world and draw in a closed shadow root. The page is still untrusted: it can hide or remove the section and may learn what it says, so the section holds only the fields above and takes no text. A click acts only when the daemon knows a person made it. Extensions are read-only: they ask about one issue address, and their buttons open links to the app, which start nothing by themselves. The section is an addition, never the only way: when its position isn't found nothing is added, and the button beside the address stays.

Rejected: built-in GitHub Projects and My issues tabs (a second product to keep in step with GitHub's); a native button over links on hover (needs separate work on iPhone, shows nothing until pointed at, misses board cards, which aren't links); a native overlay at the section's place (must follow scrolling and layout in every viewer, and other browsers can't draw one); a bar under the title (pushes the issue down); extensions asking the daemon of this Mac only (an issue with a session on another Mac would offer a second one); loading the extension in Percolator's browser (its Alloy tabs run none).

## Consequences

- Amends ADR 0066 where it rejects injected buttons; its work item, recogniser and matching are what the section uses. ADR 0069 stands: notes hold what a person types, so they stay out of the page.
- Each site needs its position rules, saved pages in the tests and a scheduled check of the live site. A new site is its own decision to take on that upkeep.
- A redesign can remove the section until the next release. It must never break the page or leave half a section.
- The section is never authority: a new field in it is a disclosure to the site, and a new action needs the daemon's person check. Agent input looks trusted to a page, so the page's word for a click is never enough.
- An extension connection never becomes a person (ADR 0005) and never gains a request that changes something.
- My issues stays a bundled panel and gains no more GitHub Projects features after its table view (#1699).
