import PercolatorProtocol

/// Turns a text view's character edits into the one op the editor model takes (#1170). The view reports each edit as
/// it lands (range in the text after it, change in length); while IME marked text is up nothing goes to the model, the
/// edits pile up and leave as ONE op once the text is committed (a composed character is one edit, never its steps).
/// Pure: hosts (AppKit now, UIKit later) feed it and read the op.
public struct EditorEditTracker: Equatable, Sendable {
    /// Lowest changed offset since the last `take`.
    private var lower: Int?
    /// Units after the changed part, the same before and after (counted from the end).
    private var tail = 0
    /// The text's length when the pile started.
    private var baseLength = 0

    public init() {}

    public var isEmpty: Bool { lower == nil }

    /// An edit: `range` is what it writes, in the text after it, `delta` its change in
    /// length; `length` the text's length after it.
    public mutating func record(range: Range<Int>, delta: Int, length: Int) {
        let tailAfter = length - range.upperBound
        if let current = lower {
            lower = min(current, range.lowerBound)
            tail = min(tail, tailAfter)
        } else {
            lower = range.lowerBound
            tail = tailAfter
            baseLength = length - delta
        }
    }

    /// The pile as one op against the text before it (nil when nothing changed); `slice` reads the text now. Resets.
    public mutating func take(length: Int, slice: (Range<Int>) -> String) -> TextOp? {
        defer { self = EditorEditTracker() }
        guard let lower else { return nil }
        let start = min(lower, length - tail, baseLength - tail)
        let removed = baseLength - tail - start
        let inserted = slice(start ..< (length - tail))
        guard removed > 0 || !inserted.isEmpty else { return nil }
        return TextOp(offset: start, length: removed, text: inserted)
    }

    /// Drops the pile (the view's text was replaced from the model).
    public mutating func reset() { self = EditorEditTracker() }
}

/// Typing rules the editor hosts share (#1170).
public enum EditorTyping {
    /// Whether `op` joins the previous undo step: a plain insertion (no line break) right where the last one ended, or a
    /// backspace right before where the last deletion began. Anything else (paste, Return, a jump) starts a new step.
    public static func coalesces(_ op: TextOp, after previous: TextOp?) -> Bool {
        guard let previous else { return false }
        let typed = op.length == 0 && op.text.utf16.count == 1 && !isBreak(op.text)
        let typedBefore = previous.length == 0 && previous.text.utf16.count == 1 && !isBreak(previous.text)
        if typed, typedBefore { return op.offset == previous.offset + 1 }
        let deleted = op.text.isEmpty && op.length == 1
        let deletedBefore = previous.text.isEmpty && previous.length == 1
        if deleted, deletedBefore { return op.offset + 1 == previous.offset || op.offset == previous.offset }
        return false
    }

    private static func isBreak(_ text: String) -> Bool { text.contains { $0.isNewline } }

    /// `text` with every line break (`\n`, `\r\n`, lone `\r`) written as `ending`: what the person types or pastes gets
    /// the file's own (ADR 0038: new lines use the file's most common ending). Nil when nothing changes.
    public static func normalized(_ text: String, to ending: EditorLineEnding) -> String? {
        guard text.utf16.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return nil }
        var result = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\r" || scalar == "\n" {
                result.append(contentsOf: ending.text.unicodeScalars)
                if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
            } else {
                result.append(scalar)
            }
            index += 1
        }
        let normalized = String(result)
        return normalized == text ? nil : normalized
    }
}
