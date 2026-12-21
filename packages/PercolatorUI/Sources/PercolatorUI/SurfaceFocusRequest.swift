import SwiftUI

/// A plain key rather than `@Entry` (see `TaskEnvironment.swift`).
private struct SurfaceFocusRequestKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// Goes up each time the host asks the tab shown here to take keyboard focus (#1502: ⌃⌘ + arrow, a click), for
    /// surfaces focused through SwiftUI (`@FocusState`): the host focuses an AppKit view itself.
    public var surfaceFocusRequest: Int {
        get { self[SurfaceFocusRequestKey.self] }
        set { self[SurfaceFocusRequestKey.self] = newValue }
    }
}
