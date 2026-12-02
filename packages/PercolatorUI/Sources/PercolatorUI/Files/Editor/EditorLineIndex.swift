import Foundation
import PercolatorProtocol

/// Where each line of an editor's text starts (UTF-16), and which break ended the line before, kept up to date per op
/// without rescanning the whole text (a 4 MiB file is edited a keystroke at a time). Breaks are `\n`, `\r\n` and a lone
/// `\r`, as the daemon counts them. Pure: the gutter, `Ln X, Col Y` and the line-ending label read it.
public struct EditorLineIndex: Equatable, Sendable {
    public enum Break: UInt8, Sendable {
        case lf, crlf, cr

        var width: Int { self == .crlf ? 2 : 1 }
    }

    /// The UTF-16 offset each line after the first starts at, ascending.
    public private(set) var starts: [Int] = []
    /// The break before each `starts` entry.
    public private(set) var breaks: [Break] = []
    public private(set) var length = 0

    public init(_ text: String = "") {
        let units = Array(text.utf16)
        length = units.count
        (starts, breaks) = Self.scan(units, base: 0, firstChars: 0 ..< units.count)
    }

    /// Lines in the text (an empty text, or one ending in a break, still has a last, empty line).
    public var lineCount: Int { starts.count + 1 }

    /// The zero-based line holding `offset` (an offset right after a break is on the next line).
    public func line(at offset: Int) -> Int {
        partition { starts[$0] <= offset }
    }

    /// Where zero-based `line` starts.
    public func start(ofLine line: Int) -> Int {
        guard line > 0, !starts.isEmpty else { return 0 }
        return starts[min(line, starts.count) - 1]
    }

    /// Where zero-based `line`'s text ends (before its break; the text's end for the last line).
    public func end(ofLine line: Int) -> Int {
        guard line < starts.count else { return length }
        return starts[line] - breaks[line].width
    }

    /// 1-based line and UTF-16 column of `offset`.
    public func position(of offset: Int) -> (line: Int, column: Int) {
        let clamped = max(0, min(offset, length))
        let line = line(at: clamped)
        return (line + 1, clamped - start(ofLine: line) + 1)
    }

    /// How many breaks of each kind.
    public var breakCounts: [Break: Int] {
        breaks.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    /// Applies `op` (against the text this index describes); `after` is the text once it applied.
    public mutating func apply(_ op: TextOp, after: String) {
        let units = after.utf16
        apply(op) { range in
            let lower = units.index(units.startIndex, offsetBy: range.lowerBound)
            let upper = units.index(lower, offsetBy: range.count)
            return Array(units[lower ..< upper])
        }
    }

    /// Applies `op`; `slice` reads a range of the text once it applied. Only the units around the op are read: the
    /// breaks whose first character lies in [op start - 1, op end in the old text] are scanned again, the rest kept
    /// (shifted). A `\r` + `\n` pair may join or split at either edge, hence the unit on each side.
    public mutating func apply(_ op: TextOp, slice: (Range<Int>) -> [UInt16]) {
        let inserted = op.text.utf16.count
        let delta = inserted - op.length
        let newLength = length + delta
        // Read one unit further each way than scanned: a lookback for a `\r\n` the window starts inside, a lookahead
        // for a `\r` at its end.
        let readLower = max(0, op.offset - 2)
        let readUpper = min(newLength, op.offset + inserted + 2)
        let units = slice(readLower ..< readUpper)
        func unit(_ offset: Int) -> UInt16? {
            let index = offset - readLower
            return index >= 0 && index < units.count ? units[index] : nil
        }
        var lower = max(0, op.offset - 1)
        // The window starts on the `\n` of a `\r\n`: start at its `\r` (that break is rescanned whole).
        if lower > 0, unit(lower - 1) == 0x0D, unit(lower) == 0x0A { lower -= 1 }
        let oldUpper = op.offset + op.length
        let newUpper = op.offset + inserted
        let first = partition { firstChar($0) < lower }
        let last = partition { firstChar($0) <= oldUpper }
        let (scanned, kinds) = Self.scan(units, base: readLower, firstChars: lower ..< min(newLength, newUpper + 1))
        starts = Array(starts[..<first]) + scanned + starts[last...].map { $0 + delta }
        breaks = Array(breaks[..<first]) + kinds + breaks[last...]
        length = newLength
    }

    private func firstChar(_ index: Int) -> Int { starts[index] - breaks[index].width }

    /// The first index where `isBefore` turns false (it must be true for a prefix only).
    private func partition(_ isBefore: (Int) -> Bool) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if isBefore(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The breaks whose first character lies in `firstChars`; `units[0]` is the text's unit at `base`.
    private static func scan(_ units: [UInt16], base: Int, firstChars: Range<Int>) -> ([Int], [Break]) {
        var starts: [Int] = [], breaks: [Break] = []
        var offset = firstChars.lowerBound
        while offset < firstChars.upperBound {
            let index = offset - base
            guard index < units.count else { break }
            switch units[index] {
            case 0x0A:
                starts.append(offset + 1)
                breaks.append(.lf)
            case 0x0D:
                if index + 1 < units.count, units[index + 1] == 0x0A {
                    starts.append(offset + 2)
                    breaks.append(.crlf)
                    offset += 1
                } else {
                    starts.append(offset + 1)
                    breaks.append(.cr)
                }
            default: break
            }
            offset += 1
        }
        return (starts, breaks)
    }
}
