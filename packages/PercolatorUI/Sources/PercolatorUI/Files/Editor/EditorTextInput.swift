import Foundation
import PercolatorClient
import PercolatorProtocol

/// The UIKit editor's op mapping (#1173): what `UITextView` reports per change, turned into the ops `EditorDocument`
/// takes. UIKit asks before each change it makes for the person (`willChange`: typing, paste, delete, autocorrect) and
/// reports after (`didChange`), but sets IME marked text and live dictation without asking, and the find navigator's
/// Replace may not ask either. So: asked-for changes pile up (`EditorEditTracker`) and leave as one op; a composition
/// (marked text up, or dictation running) leaves nothing until it ends, then ONE op, read by comparing the view's text
/// with the document's (`EditorTextDiff`); so does any change the pile can't account for. Pure: the UIKit host feeds it.
public struct EditorTextInput: Equatable, Sendable {
    /// What the host does with a change UIKit asks about.
    public enum Decision: Equatable, Sendable {
        /// Let UIKit make it (recorded).
        case accept
        /// Refuse it and insert this instead over the same range (line breaks written as the file's, ADR 0038).
        case insert(String)
    }

    /// An edit for the document.
    public struct Commit: Equatable, Sendable {
        public let op: TextOp
        /// One typed character or deletion (joins the typing undo step).
        public let typing: Bool
    }

    private var tracker = EditorEditTracker()
    /// Asked-for changes since the last commit.
    private var changes = 0
    /// The text's length before the first of them (the pile describes changes from a text this long).
    private var baseLength: Int?
    /// The only asked-for change, while there is just one.
    private var firstChange: TextOp?
    /// A composition or an unasked change happened since the last commit: the pile doesn't describe it.
    private var unaccounted = false
    /// Dictation is running (UIKit's `dictationRecordingDidEnd` ends recording; results may still arrive until
    /// `dictationEnded`).
    public private(set) var dictating = false

    public init() {}

    /// Something since the last commit is still to be handed over (a commit may be due once nothing composes).
    public var hasPending: Bool { unaccounted || !tracker.isEmpty }

    /// A composition (or an unasked change) is waiting: once nothing composes it is due, whatever reports it.
    public var hasComposition: Bool { unaccounted }

    /// UIKit asks to replace `range` (UTF-16) of a text `length` long with `text`. `composing`: marked text is up (its
    /// steps are never normalized: the composition is the person's until it ends).
    public mutating func willChange(range: NSRange, text: String, length: Int, composing: Bool, ending: EditorLineEnding) -> Decision {
        if !composing, !dictating, let normalized = EditorTyping.normalized(text, to: ending) { return .insert(normalized) }
        let inserted = text.utf16.count
        if baseLength == nil { baseLength = length }
        tracker.record(
            range: range.location ..< (range.location + inserted), delta: inserted - range.length, length: length - range.length + inserted
        )
        changes += 1
        firstChange = changes == 1 ? TextOp(offset: range.location, length: range.length, text: text) : nil
        if composing { unaccounted = true }
        return .accept
    }

    public mutating func dictationStarted() {
        dictating = true
        unaccounted = true
    }

    public mutating func dictationEnded() { dictating = false }

    /// The view's text changed: `text` is it now, `mirror` the document's (the text before everything since the last
    /// commit). The edit to hand over, nil while something composes (marked text, dictation) or when nothing changed.
    public mutating func didChange(text: NSString, mirror: NSString, composing: Bool) -> Commit? {
        if composing || dictating {
            unaccounted = true
            return nil
        }
        defer { reset() }
        // The pile is UIKit's word for what it changed; trusted only when it started from the document's text.
        let trusted = !unaccounted && baseLength == mirror.length
        let typing = trusted && firstChange.map(Self.isKeystroke) == true
        if trusted, let op = tracker.take(length: text.length, slice: { text.substring(with: NSRange($0)) }) {
            return Commit(op: op, typing: typing)
        }
        guard let op = EditorTextDiff.op(from: mirror, to: text) else { return nil }
        return Commit(op: op, typing: false)
    }

    /// Drops everything pending (the view's text was replaced from the document).
    public mutating func reset() {
        let dictating = dictating
        self = EditorTextInput()
        self.dictating = dictating
    }

    private static func isKeystroke(_ change: TextOp) -> Bool {
        (change.length == 0 && change.text.utf16.count == 1) || (change.length == 1 && change.text.isEmpty)
    }
}

/// The one replacement turning one text into another (#1173): the common start and end kept, the middle replaced. Never
/// splits a surrogate pair. Nil when they are equal.
public enum EditorTextDiff {
    /// `ops`, applied in order to a text of `length` UTF-16 units, each replace inside the text the one before left.
    public static func fits(_ ops: [TextOp], length: Int) -> Bool {
        var length = length
        for op in ops {
            guard op.offset >= 0, op.length >= 0, op.offset + op.length <= length else { return false }
            length += op.text.utf16.count - op.length
        }
        return true
    }

    /// `selection` inside a text of `length` UTF-16 units.
    public static func clamped(_ selection: EditorSelection, length: Int) -> NSRange {
        let location = min(max(0, selection.location), length)
        return NSRange(location: location, length: min(max(0, selection.length), length - location))
    }

    public static func op(from old: NSString, to new: NSString) -> TextOp? {
        let oldLength = old.length, newLength = new.length
        let shorter = min(oldLength, newLength)
        var prefix = commonPrefix(old, new, limit: shorter)
        if prefix == oldLength, prefix == newLength { return nil }
        // Back off a pair split in two (a high surrogate kept, its low one replaced).
        if prefix > 0, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = commonSuffix(old, new, limit: shorter - prefix)
        if suffix > 0, UTF16.isTrailSurrogate(old.character(at: oldLength - suffix)) { suffix -= 1 }
        let removed = oldLength - prefix - suffix
        let inserted = new.substring(with: NSRange(location: prefix, length: newLength - prefix - suffix))
        return TextOp(offset: prefix, length: removed, text: inserted)
    }

    private static let chunk = 4096

    private static func commonPrefix(_ a: NSString, _ b: NSString, limit: Int) -> Int {
        var bufferA = [unichar](repeating: 0, count: chunk), bufferB = [unichar](repeating: 0, count: chunk)
        var done = 0
        while done < limit {
            let count = min(chunk, limit - done)
            a.getCharacters(&bufferA, range: NSRange(location: done, length: count))
            b.getCharacters(&bufferB, range: NSRange(location: done, length: count))
            for index in 0 ..< count where bufferA[index] != bufferB[index] { return done + index }
            done += count
        }
        return limit
    }

    private static func commonSuffix(_ a: NSString, _ b: NSString, limit: Int) -> Int {
        var bufferA = [unichar](repeating: 0, count: chunk), bufferB = [unichar](repeating: 0, count: chunk)
        var done = 0
        while done < limit {
            let count = min(chunk, limit - done)
            a.getCharacters(&bufferA, range: NSRange(location: a.length - done - count, length: count))
            b.getCharacters(&bufferB, range: NSRange(location: b.length - done - count, length: count))
            for index in stride(from: count - 1, through: 0, by: -1) where bufferA[index] != bufferB[index] {
                return done + (count - 1 - index)
            }
            done += count
        }
        return limit
    }
}
