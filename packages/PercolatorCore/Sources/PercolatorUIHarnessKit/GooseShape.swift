/// One shape of the Goose Alarm mascot (#1208): SVG path data limited to absolute `M`, `L`, `C` and `Z`, the only
/// commands the art uses. `ops` holds one letter per command, `points` their coordinates in order (x, y pairs).
struct GooseShape: Equatable, Sendable {
    var ops: String
    var points: [Double]

    /// Reads `svg` path data; nil for anything else (another command, relative ones, a missing or bad number), so a
    /// typo in the art fails its test instead of drawing a broken goose.
    init?(svg: String) {
        var ops = ""
        var points: [Double] = []
        var scanner = Scanner(svg)
        while let letter = scanner.letter() {
            let count: Int
            switch letter {
            case "M", "L": count = 2
            case "C": count = 6
            case "Z": count = 0
            default: return nil
            }
            if ops.isEmpty && letter != "M" { return nil }
            for _ in 0..<count {
                guard let number = scanner.number() else { return nil }
                points.append(number)
            }
            ops.append(letter)
        }
        guard scanner.atEnd, !ops.isEmpty else { return nil }
        self.ops = ops
        self.points = points
    }

    init(ops: String, points: [Double]) {
        self.ops = ops
        self.points = points
    }

    /// Every point scaled by `scale`, then moved by (`dx`, `dy`).
    func transformed(scale: Double, dx: Double, dy: Double) -> GooseShape {
        GooseShape(ops: ops, points: points.enumerated().map { index, value in value * scale + (index.isMultiple(of: 2) ? dx : dy) })
    }

    /// Walks `svg` path data: a command letter, or a number after separators (spaces, commas).
    private struct Scanner {
        let characters: [Character]
        var index = 0

        init(_ text: String) { characters = Array(text) }

        var atEnd: Bool {
            mutating get { skipSeparators(); return index == characters.count }
        }

        mutating func letter() -> Character? {
            skipSeparators()
            guard index < characters.count, characters[index].isLetter else { return nil }
            defer { index += 1 }
            return characters[index]
        }

        mutating func number() -> Double? {
            skipSeparators()
            let start = index
            if index < characters.count, characters[index] == "-" { index += 1 }
            while index < characters.count, characters[index].isNumber || characters[index] == "." { index += 1 }
            return Double(String(characters[start..<index]))
        }

        private mutating func skipSeparators() {
            while index < characters.count, characters[index] == " " || characters[index] == "," || characters[index].isNewline {
                index += 1
            }
        }
    }
}
