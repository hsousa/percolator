import Foundation

/// Replace `length` UTF-16 units at `offset` with `text` (ADR 0038). In an ordered list each op's offsets are against the
/// text after the ops before it.
public struct TextOp: Codable, Sendable, Hashable {
    public var offset: Int
    public var length: Int
    public var text: String

    public init(offset: Int, length: Int, text: String) {
        self.offset = offset
        self.length = length
        self.text = text
    }

    private enum CodingKeys: String, CodingKey { case offset, length, text }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        offset = try container.decode(Int.self, forKey: .offset)
        length = try container.decode(Int.self, forKey: .length)
        text = try container.decode(String.self, forKey: .text)
        guard offset >= 0, length >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .offset, in: container, debugDescription: "negative range")
        }
    }
}

/// One client edit: ordered ops against the buffer at `baseRevision`.
public struct TextEdit: Codable, Sendable, Hashable {
    public var baseRevision: Int
    public var ops: [TextOp]

    public init(baseRevision: Int, ops: [TextOp]) {
        self.baseRevision = baseRevision
        self.ops = ops
    }

    private enum CodingKeys: String, CodingKey { case baseRevision, ops }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        baseRevision = try container.decode(Int.self, forKey: .baseRevision)
        ops = try container.decode([TextOp].self, forKey: .ops)
        guard baseRevision >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .baseRevision, in: container, debugDescription: "negative revision")
        }
    }
}

/// Who wrote an edit; orders concurrent inserts at one offset (byte order, then the inserted text). `disk` = an external
/// change the daemon read from the file. One per writer: two writers sharing an id tie by text alone.
public struct TextAuthor: RawRepresentable, Codable, Sendable, Hashable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public static let disk = TextAuthor("disk")
}

public enum TextOpError: Error, Sendable, Hashable {
    case outOfBounds
    case splitsSurrogatePair
    case splitsLineEnding
    /// An out-of-order edit past `TextOT.maxUnorderedOps`.
    case tooManyOps
}

/// THE plain-text OT for daemon and clients (ADR 0038): one server, replace-range ops in UTF-16 units.
public enum TextOT {
    /// Largest offset or length `transform` takes: far past any frame-sized text.
    public static let maxUnits = 1 << 32
    /// Most ops `transform` takes per edit unless each op lies at or after the previous one's end (typing, `diff`):
    /// those compose in one pass, others pairwise (quadratic).
    public static let maxUnorderedOps = 1000

    /// Applies `ops` in order. Refuses a range out of bounds or one splitting a surrogate pair; a CRLF split is allowed
    /// (a transformed op may land inside a pair a concurrent edit formed): `validate` refuses it for authored ops.
    public static func apply(_ ops: [TextOp], to text: String) throws -> String {
        var units = Array(text.utf16)
        for op in ops { try apply(op, to: &units, checkingLineEndings: false) }
        return String(decoding: units, as: UTF16.self)
    }

    /// `apply`'s checks plus no boundary inside a `\r\n`: run on ops the person authored, against the text they were
    /// authored on. Derived ops (transformed, inverted, diffed) skip it.
    public static func validate(_ ops: [TextOp], in text: String) throws {
        var units = Array(text.utf16)
        for op in ops { try apply(op, to: &units, checkingLineEndings: true) }
    }

    /// Two concurrent edits on one text -> `(a', b')` with `apply(b', apply(a))` == `apply(a', apply(b))`.
    /// Inserts at one offset order by author, then text; an insert inside the other's deleted range survives.
    /// Throws `outOfBounds` for a negative field or one past `maxUnits` (it sees no text, so ops off the wire can't overflow
    /// it), `tooManyOps` past `maxUnorderedOps`; otherwise assumes both edits are in bounds of the shared text: `apply`
    /// refuses the result if not.
    public static func transform(
        _ a: [TextOp], by authorA: TextAuthor, _ b: [TextOp], by authorB: TextAuthor
    ) throws -> ([TextOp], [TextOp]) {
        for op in a + b where !(0...maxUnits).contains(op.offset) || !(0...maxUnits).contains(op.length) {
            throw TextOpError.outOfBounds
        }
        let (aPrime, bPrime) = transform(try compose(a), try compose(b)) { insertA, insertB in
            precedes(authorA, insertA, authorB, insertB)
        }
        return (ops(of: aPrime), ops(of: bPrime))
    }

    /// The inverse of `ops` applied to `text` (undo): applied to `apply(ops, text)` it gives `text` back. Undo after later
    /// edits: transform the inverse through each later edit in turn, each with its own author
    /// (`inverse = transform(inverse, by: me, edit, by: itsAuthor).0`).
    public static func invert(_ ops: [TextOp], appliedTo text: String) throws -> [TextOp] {
        var units = Array(text.utf16)
        var inverse: [TextOp] = []
        for op in ops {
            try check(op, in: units, checkingLineEndings: false)
            let removed = String(decoding: units[op.offset..<(op.offset + op.length)], as: UTF16.self)
            inverse.append(TextOp(offset: op.offset, length: op.text.utf16.count, text: removed))
            units.replaceSubrange(op.offset..<(op.offset + op.length), with: op.text.utf16)
        }
        return inverse.reversed()
    }

    /// Ops turning `from` into `to` (exact UTF-16), line diff then character diff inside changed lines; never splits a
    /// surrogate pair or a `\r\n`.
    public static func diff(from: String, to: String) -> [TextOp] {
        ops(of: TextDiff(from: Array(from.utf16), to: Array(to.utf16)).components())
    }

    // MARK: ops

    private static func apply(_ op: TextOp, to units: inout [UInt16], checkingLineEndings: Bool) throws {
        try check(op, in: units, checkingLineEndings: checkingLineEndings)
        units.replaceSubrange(op.offset..<(op.offset + op.length), with: op.text.utf16)
    }

    private static func check(_ op: TextOp, in units: [UInt16], checkingLineEndings: Bool) throws {
        guard op.offset >= 0, op.length >= 0, op.offset <= units.count, op.length <= units.count - op.offset else {
            throw TextOpError.outOfBounds
        }
        for boundary in [op.offset, op.offset + op.length] where boundary > 0 && boundary < units.count {
            let before = units[boundary - 1]
            let after = units[boundary]
            if UTF16.isLeadSurrogate(before) && UTF16.isTrailSurrogate(after) { throw TextOpError.splitsSurrogatePair }
            if checkingLineEndings && before == 0x0D && after == 0x0A { throw TextOpError.splitsLineEnding }
        }
    }

    private static func precedes(
        _ authorA: TextAuthor, _ a: ArraySlice<UInt16>, _ authorB: TextAuthor, _ b: ArraySlice<UInt16>
    ) -> Bool {
        let nameA = Array(authorA.rawValue.utf8)
        let nameB = Array(authorB.rawValue.utf8)
        if nameA != nameB { return nameA.lexicographicallyPrecedes(nameB) }
        return a.lexicographicallyPrecedes(b)
    }

    /// Sequential ops -> one component op over the base text.
    private static func compose(_ ops: [TextOp]) throws -> [TextComponent] {
        if let ascending = composeAscending(ops) { return ascending }
        guard ops.count <= maxUnorderedOps else { throw TextOpError.tooManyOps }
        return ops.reduce(into: []) { composed, op in
            var single = TextComponents()
            single.retain(op.offset)
            single.insert(ArraySlice(op.text.utf16))
            single.delete(op.length)
            composed = compose(composed, single.parts)
        }
    }

    /// One pass when each op starts at or after the previous op's end (its offset minus the units it added so far is
    /// its base offset); nil otherwise.
    private static func composeAscending(_ ops: [TextOp]) -> [TextComponent]? {
        var out = TextComponents()
        var basePosition = 0
        var shift = 0
        for op in ops {
            let baseOffset = op.offset - shift
            guard baseOffset >= basePosition else { return nil }
            let inserted = ArraySlice(op.text.utf16)
            out.retain(baseOffset - basePosition)
            out.insert(inserted)
            out.delete(op.length)
            basePosition = baseOffset + op.length
            shift += inserted.count - op.length
        }
        return out.parts
    }

    /// Component op -> sequential replace ops (left to right, offsets in the text being built).
    static func ops(of components: [TextComponent]) -> [TextOp] {
        var result: [TextOp] = []
        var position = 0
        var deleted = 0
        var inserted: [UInt16] = []
        func flush() {
            guard deleted > 0 || !inserted.isEmpty else { return }
            result.append(TextOp(offset: position, length: deleted, text: String(decoding: inserted, as: UTF16.self)))
            position += inserted.count
            deleted = 0
            inserted = []
        }
        for component in components {
            switch component {
            case .retain(let count):
                flush()
                position += count
            case .insert(let units): inserted += units
            case .delete(let count): deleted += count
            }
        }
        flush()
        return result
    }

    /// `a` then `b` as one op; past its last component an op retains the rest.
    private static func compose(_ a: [TextComponent], _ b: [TextComponent]) -> [TextComponent] {
        var out = TextComponents()
        var left = ComponentCursor(a)
        var right = ComponentCursor(b)
        while true {
            switch (left.current, right.current) {
            case (.delete(let count)?, _):
                out.delete(count)
                left.advance()
            case (_, .insert(let units)?):
                out.insert(units)
                right.advance()
            case (nil, nil):
                return out.parts
            case (nil, .retain(let count)?):
                out.retain(count)
                right.advance()
            case (nil, .delete(let count)?):
                out.delete(count)
                right.advance()
            case (.retain(let count)?, nil):
                out.retain(count)
                left.advance()
            case (.insert(let units)?, nil):
                out.insert(units)
                left.advance()
            case (.retain(let x)?, .retain(let y)?):
                let count = min(x, y)
                out.retain(count)
                left.consume(count)
                right.consume(count)
            case (.insert(let units)?, .delete(let y)?):
                let count = min(units.count, y)
                left.consume(count)
                right.consume(count)
            case (.insert(let units)?, .retain(let y)?):
                let count = min(units.count, y)
                out.insert(units.prefix(count))
                left.consume(count)
                right.consume(count)
            case (.retain(let x)?, .delete(let y)?):
                let count = min(x, y)
                out.delete(count)
                left.consume(count)
                right.consume(count)
            }
        }
    }

    private static func transform(
        _ a: [TextComponent], _ b: [TextComponent], aFirst: (ArraySlice<UInt16>, ArraySlice<UInt16>) -> Bool
    ) -> ([TextComponent], [TextComponent]) {
        var aPrime = TextComponents()
        var bPrime = TextComponents()
        var left = ComponentCursor(a)
        var right = ComponentCursor(b)
        func leftInserts(_ units: ArraySlice<UInt16>) {
            aPrime.insert(units)
            bPrime.retain(units.count)
            left.advance()
        }
        func rightInserts(_ units: ArraySlice<UInt16>) {
            aPrime.retain(units.count)
            bPrime.insert(units)
            right.advance()
        }
        while true {
            switch (left.current, right.current) {
            case (nil, nil):
                return (aPrime.parts, bPrime.parts)
            case (.insert(let units)?, .insert(let other)?):
                if aFirst(units, other) { leftInserts(units) } else { rightInserts(other) }
            case (.insert(let units)?, _):
                leftInserts(units)
            case (_, .insert(let units)?):
                rightInserts(units)
            case (nil, .retain(let count)?):
                bPrime.retain(count)
                right.advance()
            case (nil, .delete(let count)?):
                bPrime.delete(count)
                right.advance()
            case (.retain(let count)?, nil):
                aPrime.retain(count)
                left.advance()
            case (.delete(let count)?, nil):
                aPrime.delete(count)
                left.advance()
            case (.retain(let x)?, .retain(let y)?):
                let count = min(x, y)
                aPrime.retain(count)
                bPrime.retain(count)
                left.consume(count)
                right.consume(count)
            case (.delete(let x)?, .delete(let y)?):
                let count = min(x, y)
                left.consume(count)
                right.consume(count)
            case (.delete(let x)?, .retain(let y)?):
                let count = min(x, y)
                aPrime.delete(count)
                left.consume(count)
                right.consume(count)
            case (.retain(let x)?, .delete(let y)?):
                let count = min(x, y)
                bPrime.delete(count)
                left.consume(count)
                right.consume(count)
            }
        }
    }
}

enum TextComponent: Hashable {
    case retain(Int)
    case insert(ArraySlice<UInt16>)
    case delete(Int)
}

/// Builds a canonical component op: runs merged, an insert before an adjacent delete, no trailing retain.
struct TextComponents {
    private(set) var parts: [TextComponent] = []
    private var pendingRetain = 0

    mutating func retain(_ count: Int) {
        pendingRetain += count
    }

    mutating func insert(_ units: ArraySlice<UInt16>) {
        guard !units.isEmpty else { return }
        flushRetain()
        var trailingDelete: TextComponent?
        if case .delete? = parts.last { trailingDelete = parts.removeLast() }
        // Taken out of the array first so the append grows it in place.
        if case .insert(var existing)? = parts.last {
            parts.removeLast()
            existing.append(contentsOf: units)
            parts.append(.insert(existing))
        } else {
            parts.append(.insert(units))
        }
        if let trailingDelete { parts.append(trailingDelete) }
    }

    mutating func delete(_ count: Int) {
        guard count > 0 else { return }
        flushRetain()
        if case .delete(let existing)? = parts.last {
            parts[parts.count - 1] = .delete(existing + count)
        } else {
            parts.append(.delete(count))
        }
    }

    private mutating func flushRetain() {
        // Retains only gather here, so the last part is never a retain.
        guard pendingRetain > 0 else { return }
        parts.append(.retain(pendingRetain))
        pendingRetain = 0
    }
}

/// Walks components, splitting one when the other side consumes part of it.
private struct ComponentCursor {
    private let parts: [TextComponent]
    private var index = 0
    private(set) var current: TextComponent?

    init(_ parts: [TextComponent]) {
        self.parts = parts
        current = parts.first
    }

    mutating func advance() {
        index += 1
        current = index < parts.count ? parts[index] : nil
    }

    mutating func consume(_ count: Int) {
        switch current {
        case .retain(let total)? where total > count: current = .retain(total - count)
        case .delete(let total)? where total > count: current = .delete(total - count)
        case .insert(let units)? where units.count > count: current = .insert(units.dropFirst(count))
        default: advance()
        }
    }
}
