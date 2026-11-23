import SwiftUI

/// Opens the Diff tab on a changed file (#851): the host's closure with the session folder a diff block's file must be
/// under to offer Open in Diff Pane. nil where the host can't (iOS, a session without a folder).
public struct DiffOpener {
    public let root: String
    public let open: @MainActor (String) -> Void

    public init(root: String, open: @escaping @MainActor (String) -> Void) {
        self.root = root
        self.open = open
    }
}

/// A plain key rather than `@Entry`, which warns about closures (as `OpenTaskKey`).
private struct DiffOpenerKey: EnvironmentKey {
    static var defaultValue: DiffOpener? { nil }
}

public extension EnvironmentValues {
    var diffOpener: DiffOpener? {
        get { self[DiffOpenerKey.self] }
        set { self[DiffOpenerKey.self] = newValue }
    }
}
