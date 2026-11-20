import Foundation

/// An auto-renamed session's title typing in (#233): when a session whose name was pending (`Session.namePending`,
/// #209) gets its name, the sidebar row and the window title show it a character at a time. A manual rename, a
/// session seen for the first time, or a name changing again mid-typing shows at once. Pure: times are `Duration`s
/// since any origin.
struct TitleReveal<ID: Hashable> {
    struct Entry: Equatable {
        var name: String
        var pending: Bool
    }

    struct Typing: Equatable {
        let name: String
        let start: Duration
    }

    /// Each character's time, shortened so the whole name takes at most `maxDuration`.
    static var perCharacter: Duration { .milliseconds(30) }
    static var maxDuration: Duration { .milliseconds(600) }

    private var seen: [ID: Entry] = [:]
    private(set) var typing: [ID: Typing] = [:]

    /// The sessions as they are now: a name pending until the last call and given since starts typing from `now`.
    /// Sessions gone are forgotten.
    mutating func observe(_ sessions: [ID: Entry], at now: Duration) {
        for (id, entry) in sessions {
            if seen[id]?.pending == true, !entry.pending, !entry.name.isEmpty {
                typing[id] = Typing(name: entry.name, start: now)
            } else if let shown = typing[id], shown.name != entry.name || entry.pending {
                typing[id] = nil
            }
        }
        seen = sessions
        typing = typing.filter { sessions[$0.key] != nil && !isDone($0.value, at: now) }
    }

    /// What `id`'s title shows at `now` for `name` (its current name): a prefix while it types, else `name`.
    func shown(_ id: ID, name: String, at now: Duration) -> String {
        guard let typing = typing[id], typing.name == name else { return name }
        let count = name.count
        let revealed = min(count, max(1, Int(((now - typing.start) / Self.step(count: count)).rounded(.down)) + 1))
        return String(name.prefix(revealed))
    }

    /// `id`'s title still types at `now`.
    func isTyping(_ id: ID, at now: Duration) -> Bool { typing[id].map { !isDone($0, at: now) } ?? false }

    /// Some title still types at `now`.
    func isTyping(at now: Duration) -> Bool { typing.values.contains { !isDone($0, at: now) } }

    /// How long until the next character shows (the soonest across titles); nil when none types.
    func nextChange(at now: Duration) -> Duration? {
        typing.values.filter { !isDone($0, at: now) }.map { typing in
            let step = Self.step(count: typing.name.count)
            let shown = Int(((now - typing.start) / step).rounded(.down)) + 1
            return typing.start + step * shown - now
        }.min()
    }

    /// Typing done: the last character showed.
    private func isDone(_ typing: Typing, at now: Duration) -> Bool {
        now - typing.start >= Self.step(count: typing.name.count) * (typing.name.count - 1)
    }

    static func step(count: Int) -> Duration {
        guard count > 1 else { return perCharacter }
        return min(perCharacter, maxDuration / (count - 1))
    }
}
