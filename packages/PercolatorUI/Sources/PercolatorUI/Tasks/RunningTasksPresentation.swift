import Foundation

/// What a sidebar row says about its session's running tasks (its tooltip and label; the row shows only the icon,
/// `symbol`). Pure; nil when none run.
public struct RunningTasksPresentation: Equatable, Sendable {
    public static let symbol = "square.stack.3d.up"
    public let label: String

    public init?(count: Int) {
        guard count > 0 else { return nil }
        label = count == 1
            ? String(localized: "1 running task", bundle: #bundle)
            : String(localized: "\(count) running tasks", bundle: #bundle)
    }
}
