import Foundation

/// A text field's draft against the value the host holds. Host events replace the field's text only when the user has
/// not changed it, so an unrelated `host.settings` event (or another client's edit of the same value) never clobbers
/// typing; the text is committed on submit or focus loss, and only when it differs from what the host holds.
public struct TextDraft: Equatable, Sendable {
    public var text: String
    /// What the host last reported.
    public private(set) var baseline: String

    public init(_ value: String) {
        text = value
        baseline = value
    }

    public var isDirty: Bool { text != baseline }

    /// The text to send, nil when it equals the host's value.
    public var committable: String? { isDirty ? text : nil }

    /// The text was handed to the host: it is the baseline now, so it is not sent again (focus loss then disappear, or a
    /// rebuild after a refusal) and the host's echo of the same text leaves the field alone.
    public mutating func markCommitted() { baseline = text }

    /// The host refused the committed text and still holds `value`: the text stays, and is sent on the next commit.
    public mutating func markRefused(keeping value: String) { baseline = value }

    /// The host reports `value`. Unchanged = nothing happens; changed = the text follows unless the user is editing it.
    public mutating func reseed(to value: String, isEditing: Bool) {
        guard value != baseline else { return }
        let touched = isDirty
        baseline = value
        if !(isEditing && touched) { text = value }
    }
}
