/// Keyboard focus in a drawn row's toolbar (#200): with Full Keyboard Access on, Tab and Shift-Tab walk a message row's
/// enabled buttons (`ids`, in toolbar order) before leaving the row; the row itself is the window's key view.
enum MessageToolbarKeyFocus {
    enum Step: Equatable {
        /// Focus moves to this button.
        case focus(String)
        /// Past the row's first or last button: the window's next or previous key view.
        case leave
    }

    /// The button focus lands on when it enters the row: Tab its first, Shift-Tab its last; nil: none is enabled.
    static func entry(_ ids: [String], forward: Bool) -> String? {
        forward ? ids.first : ids.last
    }

    /// Tab (`forward`) or Shift-Tab from `current`: the next or previous button, else out of the row. A `current` no
    /// longer enabled (or none) enters afresh.
    static func step(from current: String?, in ids: [String], forward: Bool) -> Step {
        guard let current, let index = ids.firstIndex(of: current) else {
            return entry(ids, forward: forward).map(Step.focus) ?? .leave
        }
        let next = forward ? index + 1 : index - 1
        return ids.indices.contains(next) ? .focus(ids[next]) : .leave
    }
}
