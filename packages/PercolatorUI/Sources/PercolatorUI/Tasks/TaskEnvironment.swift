import SwiftUI

/// Opens the Tasks tab with the task of this key selected; nil where the host can't. A plain key rather than `@Entry`,
/// which warns about closures: this one is built once per `AgentSurfaceView` body and only read when a button is pressed.
private struct OpenTaskKey: EnvironmentKey {
    static var defaultValue: ((String) -> Void)? { nil }
}

private struct TaskKeysByToolUseKey: EnvironmentKey {
    static var defaultValue: [String: String] { [:] }
}

extension EnvironmentValues {
    var openTask: ((String) -> Void)? {
        get { self[OpenTaskKey.self] }
        set { self[OpenTaskKey.self] = newValue }
    }

    /// Task keys by the tool call that started them, so a subagent block can offer "Open in Tasks".
    var taskKeysByToolUse: [String: String] {
        get { self[TaskKeysByToolUseKey.self] }
        set { self[TaskKeysByToolUseKey.self] = newValue }
    }
}
