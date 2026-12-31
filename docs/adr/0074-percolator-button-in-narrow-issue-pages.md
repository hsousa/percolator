# 0074. A Percolator button in the header of narrow issue pages

- Status: Accepted; amends 0073
- Issue: #1705

## Context

ADR 0073 puts the section at the top of the sidebar and nowhere else. The prototype (#1706) measured that GitHub moves the sidebar below the comments when the view is under 768 points wide: on a long issue at 390 points the section is 14,700 points down the page. Percolator's browser has a button beside the address for that; the Helium and Safari extensions have nothing. Agents' tabs, side regions and iPhones are often that narrow.

## Decision

While the sidebar is below the text, Percolator also adds an icon button to the header, before GitHub's Copy link: with a dot when the issue has a session (Show Session), without one when it has none (Start Session). The section stays where it is. In a wide view there is no button. "Below" is measured from the page's layout, not from a width of ours.

GitHub draws that row of icons several times (wide, narrow and sticky header) and hides the ones not in use, so each gets a button and GitHub's own layout shows the right one. It is left out of a project panel's sticky header under 430 points, where it would wrap the issue's number.

Everything else is ADR 0073's: the same scripts, isolated world, closed shadow root and check that a person clicked.

Rejected: the button at every width (two entries side by side); moving the whole section above the text (pushes the issue down); an icon in the sticky header only (nothing at the top of the page).

## Consequences

- A second position per site to find, keep in the saved test pages and check on the live site. Either may be missing without the other: the row not found means no button, never a guess.
- The button is found by the English name "Copy link", GitHub's only stable mark there. Another language or a renamed button removes it.
- The button's label holds the session's name: the page may learn it, as it may the section's.
- Extensions gain a way in on narrow windows; there the button opens a link to the app, as the section's does.
