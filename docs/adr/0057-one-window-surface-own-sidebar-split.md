# 0057. The Mac window is one glass surface with our own sidebar split

- Status: Accepted
- Issue: #1560

## Context

The Mac window is meant to read as one surface with cards floating on it (#1501). `NavigationSplitView` draws its sidebar as Liquid Glass of its own, a private variant, so the chrome beside it had to be a second glass, given that variant by key, moved with the split view's divider, with the divider and shadow hidden by class name. The two still differed: glass samples its surroundings within its own bounds, so near a strong colour the edge between them showed. No public API removes or widens the sidebar's glass. The sidebar peek (#334) also needs a sidebar that floats, which the split view can't do.

## Decision

The main window has its own split, `ShellSplit`: one live `SidebarView` beside the detail, over a single `WindowChrome` (a behind-window material under one `NSGlassEffectView`) covering the whole window, public API only. The window owns the sidebar's state: hidden or not, and its width, in `ClientSceneState`. A placement (pinned, hidden, later peeking) only moves that one view; there is never a second sidebar.

The sidebar's toolbar buttons are one toolbar item, sized so that the title after it starts at the regions' edge, since the toolbar no longer knows about a sidebar column.

Rejected: keeping the split view and tuning the second glass (each still samples only its own bounds); hiding the split view's glass (private views, broken by any macOS update); a material without glass (loses the native look); `NSSplitViewController` with plain items (AppKit's own sidebar behaviour is what brings the glass, and nothing else in it is needed).

## Consequences

- What the split view gave for free is ours: the toggle and its command, resizing and its bounds, restoring, animation, the toolbar's alignment, keyboard and VoiceOver reach while hidden.
- No glass of its own behind the sidebar or the gutters: a second one brings the seam back.
- Regular glass is brighter than the system sidebar's. A black `tintColor` (7 % light, 34 % dark), measured against the old sidebar, brings it to the same level. An inactive window shows only the material: glass there ignores its tint. A macOS update may need the two amounts measured again.
- macOS changes to the system sidebar's look no longer reach the main window by themselves. Settings keeps `NavigationSplitView`.
- The least sidebar width is 250 pt (was 220), so its buttons fit above it.
