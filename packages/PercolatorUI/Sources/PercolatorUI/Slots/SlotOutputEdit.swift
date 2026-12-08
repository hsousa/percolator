import Foundation

/// How the output tail's text (one selectable text, lines joined by `\n`) gets from the shown lines to the new ones:
/// both hosts of `SlotOutputTextView` apply it, so an append keeps the selection and the scroll position. Pure.
enum SlotOutputEdit: Equatable {
    case unchanged
    case replace(String)
    /// Delete `drop` UTF-16 units at the start, then add `append` at the end.
    case splice(drop: Int, append: String)

    /// `oldFirst`/`newFirst`: each list's `firstLineNumber`. A snapshot restarts the numbers, so the kept lines are
    /// compared too.
    static func make(old: [String], oldFirst: Int, new: [String], newFirst: Int) -> SlotOutputEdit {
        let dropped = newFirst - oldFirst
        let kept = old.count - dropped
        guard dropped >= 0, kept > 0, new.count >= kept, new.prefix(kept).elementsEqual(old.suffix(kept)) else {
            return old == new ? .unchanged : .replace(new.joined(separator: "\n"))
        }
        let drop = old.prefix(dropped).reduce(0) { $0 + $1.utf16.count + 1 }
        let append = new.dropFirst(kept).map { "\n" + $0 }.joined()
        return drop == 0 && append.isEmpty ? .unchanged : .splice(drop: drop, append: append)
    }
}
