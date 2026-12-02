/// `TextOT.diff`: lines first (Myers), then characters (grapheme clusters compared by exact UTF-16 units, so a surrogate
/// pair or `\r\n` is never split) inside each changed run of lines. Past `maxEdits` a run is replaced whole: still exact.
struct TextDiff {
    private let from: [UInt16]
    private let to: [UInt16]
    private var out = TextComponents()

    init(from: [UInt16], to: [UInt16]) {
        self.from = from
        self.to = to
    }

    consuming func components() -> [TextComponent] {
        let fromLines = Self.lines(from)
        let toLines = Self.lines(to)
        var table: [ArraySlice<UInt16>: Int] = [:]
        func id(_ slice: ArraySlice<UInt16>) -> Int {
            if let known = table[slice] { return known }
            table[slice] = table.count
            return table.count - 1
        }
        let fromKeys = fromLines.map { id(from[$0]) }
        let toKeys = toLines.map { id(to[$0]) }
        var fromLine = 0
        var toLine = 0
        for (matchFrom, matchTo) in Self.matches(fromKeys, toKeys) + [(fromLines.count, toLines.count)] {
            if matchFrom > fromLine || matchTo > toLine {
                let fromRange = Self.span(fromLines[fromLine..<matchFrom], at: fromLine, in: fromLines, total: from.count)
                let toRange = Self.span(toLines[toLine..<matchTo], at: toLine, in: toLines, total: to.count)
                diffCharacters(from[fromRange], to[toRange])
            }
            if matchFrom < fromLines.count { out.retain(fromLines[matchFrom].count) }
            fromLine = matchFrom + 1
            toLine = matchTo + 1
        }
        return out.parts
    }

    private mutating func diffCharacters(_ a: ArraySlice<UInt16>, _ b: ArraySlice<UInt16>) {
        let fromCharacters = Self.characters(a)
        let toCharacters = Self.characters(b)
        var i = 0
        var j = 0
        for (matchFrom, matchTo) in Self.matches(fromCharacters, toCharacters) + [(fromCharacters.count, toCharacters.count)] {
            out.insert(ArraySlice(toCharacters[j..<matchTo].flatMap { $0 }))
            out.delete(fromCharacters[i..<matchFrom].reduce(0) { $0 + $1.count })
            if matchFrom < fromCharacters.count { out.retain(fromCharacters[matchFrom].count) }
            i = matchFrom + 1
            j = matchTo + 1
        }
    }

    /// Unit ranges of each line, its `\n` included; no empty last line.
    private static func lines(_ units: [UInt16]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for (index, unit) in units.enumerated() where unit == 0x0A {
            result.append(start..<(index + 1))
            start = index + 1
        }
        if start < units.count { result.append(start..<units.count) }
        return result
    }

    private static func span(_ run: ArraySlice<Range<Int>>, at index: Int, in lines: [Range<Int>], total: Int) -> Range<Int> {
        if let first = run.first, let last = run.last { return first.lowerBound..<last.upperBound }
        let start = index < lines.count ? lines[index].lowerBound : total
        return start..<start
    }

    private static func characters(_ units: ArraySlice<UInt16>) -> [[UInt16]] {
        String(decoding: units, as: UTF16.self).map { Array($0.utf16) }
    }

    /// Index pairs of a longest common subsequence in order: common prefix and suffix, Myers in between; nil-free:
    /// past the edit budget the middle has no matches.
    static func matches<T: Equatable>(_ a: [T], _ b: [T]) -> [(Int, Int)] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let middleA = Array(a[prefix..<(a.count - suffix)])
        let middleB = Array(b[prefix..<(b.count - suffix)])
        var result = (0..<prefix).map { ($0, $0) }
        result += myers(middleA, middleB).map { ($0.0 + prefix, $0.1 + prefix) }
        result += (0..<suffix).map { (a.count - suffix + $0, b.count - suffix + $0) }
        return result
    }

    /// Edit budget: keeps time ~ (n + m) * D and trace memory ~ D^2 bounded.
    private static func maxEdits(_ total: Int) -> Int { min(1000, max(16, 20_000_000 / max(total, 1))) }

    private static func myers<T: Equatable>(_ a: [T], _ b: [T]) -> [(Int, Int)] {
        let n = a.count
        let m = b.count
        guard n > 0, m > 0 else { return [] }
        let limit = min(n + m, maxEdits(n + m))
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        for d in 0...limit {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])) ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= n, y >= m { return backtrack(trace, n: n, m: m) }
            }
        }
        return []
    }

    private static func backtrack(_ trace: [[Int]], n: Int, m: Int) -> [(Int, Int)] {
        var result: [(Int, Int)] = []
        var x = n
        var y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let v = trace[d]
            func at(_ k: Int) -> Int { v[k + d + 1] }
            let k = x - y
            let previousK = (k == -d || (k != d && at(k - 1) < at(k + 1))) ? k + 1 : k - 1
            let previousX = at(previousK)
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                result.append((x - 1, y - 1))
                x -= 1
                y -= 1
            }
            if d > 0 {
                x = previousX
                y = previousY
            }
        }
        return result.reversed()
    }
}
