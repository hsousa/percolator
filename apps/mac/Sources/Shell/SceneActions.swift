import SwiftUI

/// What the menu commands can do in the focused window. Built by `RootView`; nil when no window is focused.
struct SceneActions {
    var hasSession: Bool
    var newSession: () -> Void
    var newTerminal: () -> Void
    var toggleBottom: () -> Void
    var toggleInspector: () -> Void
    var openDiff: () -> Void
    var cycleTab: (Int) -> Void
    var switchToRecent: (Int) -> Void
}

extension FocusedValues {
    @Entry var sceneActions: SceneActions?
}
