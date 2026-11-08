// Foreign windows (#344): nothing native may show from the host. Every window ordered in that is not a tab window is
// native UI Chromium opened on its own (date/time/colour picker popup `RenderWidgetPopupWindow`, measured CEF 156): it
// is made invisible BEFORE it is ordered (alpha 0, ignores mouse, sharing none, not in the Windows menu, AX hidden;
// other classes also parked off every display: a popup's park does not stick, Chromium re-places it next to the
// input) and ended on the next main turn (native_ui.h ForeignWindowEndFor: Escape to its web view = chooser closed,
// nothing chosen, then orderOut kPopupOrderOutDelayMs later if still ordered in (measured: Escape alone leaves the
// window ordered in until the next page click); else orderOut). -[NSWindow orderWindow:relativeTo:] is the funnel
// orderFront / makeKeyAndOrderFront / orderBack go through (Task 3 Step 3a measured); -[NSWindow setAlphaValue:] keeps
// a guarded window at 0 (a subclass override would escape it: RenderWidgetPopupWindow has none, measured). Policy
// only, with or without a viewer.
#pragma once

#import <AppKit/AppKit.h>

#include <cstddef>

namespace pbh {

using IsTabWindow = bool (*)(NSWindow* window);
using ParkOrigin = NSPoint (*)(NSSize size);  // an origin for a window of `size` meeting no display

// Once. Always succeeds (public AppKit method); logs the install.
bool InstallWindowGuard(IsTabWindow is_tab, ParkOrigin park);
size_t WindowsSuppressed();  // order-ins hidden + ended (stats.windows_suppressed)

}  // namespace pbh
