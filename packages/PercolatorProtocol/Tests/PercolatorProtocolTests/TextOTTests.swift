import Testing
@testable import PercolatorProtocol

/// #1167 (ADR 0038): the one-server plain-text OT both the daemon and clients run: apply, transform, diff, undo.
@Suite(.timeLimit(.minutes(1))) struct TextOTTests {
    private let alice = TextAuthor("alice")
    private let bob = TextAuthor("bob")

    private func op(_ offset: Int, _ length: Int, _ text: String) -> TextOp {
        TextOp(offset: offset, length: length, text: text)
    }

    /// Both orders of two concurrent edits reach the same text.
    private func converge(_ base: String, _ a: [TextOp], _ b: [TextOp], _ authorA: TextAuthor, _ authorB: TextAuthor) throws -> String {
        let (aPrime, bPrime) = try TextOT.transform(a, by: authorA, b, by: authorB)
        let viaA = try TextOT.apply(bPrime, to: TextOT.apply(a, to: base))
        let viaB = try TextOT.apply(aPrime, to: TextOT.apply(b, to: base))
        #expect(Array(viaA.utf16) == Array(viaB.utf16), "base \(base.debugDescription) a \(a) b \(b)")
        return viaA
    }

    // MARK: apply

    @Test func applyReplacesUTF16Ranges() throws {
        #expect(try TextOT.apply([op(0, 0, "x")], to: "") == "x")
        #expect(try TextOT.apply([op(5, 0, "!")], to: "hello") == "hello!")
        #expect(try TextOT.apply([op(1, 3, "EL")], to: "hello") == "hELo")
        #expect(try TextOT.apply([op(0, 5, "")], to: "hello") == "")
        // Ordered: the second op's offsets are against the text after the first.
        #expect(try TextOT.apply([op(0, 0, "ab"), op(2, 1, "H")], to: "hi") == "abHi")
        // Offsets count UTF-16 units: the emoji is two.
        #expect(try TextOT.apply([op(2, 0, "!")], to: "😀a") == "😀!a")
    }

    @Test func applyRefusesOutOfBoundsRanges() {
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(6, 0, "x")], to: "hello") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(4, 2, "")], to: "hello") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(-1, 0, "x")], to: "hello") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(0, -1, "x")], to: "hello") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(Int.max, Int.max, "")], to: "hello") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(1, 0, "x")], to: "") }
        // The second op is checked against the text after the first.
        #expect(throws: TextOpError.outOfBounds) { try TextOT.apply([op(0, 5, ""), op(1, 0, "x")], to: "hello") }
    }

    @Test func applyRefusesSplittingASurrogatePair() {
        #expect(throws: TextOpError.splitsSurrogatePair) { try TextOT.apply([op(1, 0, "x")], to: "😀") }
        #expect(throws: TextOpError.splitsSurrogatePair) { try TextOT.apply([op(0, 1, "")], to: "😀") }
        #expect(throws: TextOpError.splitsSurrogatePair) { try TextOT.apply([op(1, 1, "")], to: "a😀") }
    }

    @Test func validateAlsoRefusesSplittingCRLF() throws {
        #expect(throws: TextOpError.splitsLineEnding) { try TextOT.validate([op(2, 0, "x")], in: "a\r\nb") }
        #expect(throws: TextOpError.splitsLineEnding) { try TextOT.validate([op(1, 1, "")], in: "a\r\nb") }
        #expect(throws: TextOpError.splitsSurrogatePair) { try TextOT.validate([op(1, 0, "")], in: "😀") }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.validate([op(9, 0, "")], in: "😀") }
        try TextOT.validate([op(1, 2, "\n"), op(3, 0, "c")], in: "a\r\nb")
        // apply leaves a CRLF split to validate: a transformed op may land inside a pair a concurrent edit formed.
        #expect(try TextOT.apply([op(1, 0, "Y")], to: "\r\n") == "\rY\n")
    }

    // MARK: transform

    @Test func insertsAtTheSameOffsetOrderByAuthor() throws {
        let result = try converge("ab", [op(1, 0, "X")], [op(1, 0, "Y")], alice, bob)
        #expect(result == "aXYb")
        let swapped = try converge("ab", [op(1, 0, "X")], [op(1, 0, "Y")], bob, alice)
        #expect(swapped == "aYXb")
    }

    @Test func sameAuthorTiesOrderByText() throws {
        #expect(try converge("", [op(0, 0, "b")], [op(0, 0, "a")], alice, alice) == "ab")
        #expect(try converge("", [op(0, 0, "a")], [op(0, 0, "b")], alice, alice) == "ab")
    }

    @Test func overlappingDeletesDeleteTheUnion() throws {
        #expect(try converge("abcdef", [op(1, 3, "")], [op(2, 3, "")], alice, bob) == "af")
        #expect(try converge("abcdef", [op(1, 4, "")], [op(2, 1, "")], alice, bob) == "af")
        #expect(try converge("abcdef", [op(1, 2, "")], [op(1, 2, "")], alice, bob) == "adef")
    }

    @Test func anInsertInsideADeletedRangeSurvives() throws {
        #expect(try converge("abcdef", [op(1, 4, "")], [op(3, 0, "X")], alice, bob) == "aXf")
    }

    @Test func replacesOfTheSameRangeKeepBothInsertsInAuthorOrder() throws {
        #expect(try converge("abc", [op(1, 1, "X")], [op(1, 1, "Y")], bob, alice) == "aYXc")
    }

    @Test func opsAtTheEndAndOnEmptyText() throws {
        #expect(try converge("", [op(0, 0, "x")], [], alice, bob) == "x")
        #expect(try converge("ab", [op(2, 0, "x")], [op(0, 2, "")], alice, bob) == "x")
        #expect(try converge("ab", [op(2, 0, "x")], [op(2, 0, "y")], alice, TextAuthor.disk) == "abxy")
    }

    @Test func surrogatePairsAndCRLFStayWhole() throws {
        let result = try converge("a😀b\r\nc", [op(1, 2, "")], [op(3, 0, "🎉"), op(8, 0, "Z")], alice, bob)
        #expect(result == "a🎉b\r\nZc")
        let (aPrime, _) = try TextOT.transform([op(3, 0, "x")], by: alice, [op(0, 1, "")], by: bob)
        #expect(aPrime == [op(2, 0, "x")])
    }

    @Test func multiOpEditsTransformAsAWhole() throws {
        let a = [op(0, 0, "<"), op(6, 0, ">"), op(3, 1, "")]
        let b = [op(1, 3, "Q"), op(0, 0, "!")]
        #expect(try converge("hello", a, b, alice, bob) == "<!hQo>")
    }

    @Test func randomConcurrentEditsConverge() throws {
        var rng = SeededGenerator(seed: 1167)
        for _ in 0..<2000 {
            let base = randomText(&rng, maxLength: 12)
            let a = randomOps(&rng, on: base)
            let b = randomOps(&rng, on: base)
            let authors = rng.next() % 2 == 0 ? (alice, bob) : (bob, alice)
            _ = try converge(base, a, b, authors.0, authors.1)
        }
    }

    @Test func transformingAgainstAnEmptyEditIsIdentity() throws {
        let a = [op(1, 2, "x")]
        let (aPrime, empty) = try TextOT.transform(a, by: alice, [], by: bob)
        #expect(aPrime == a)
        #expect(empty.isEmpty)
    }

    /// Ascending ops (typing, `diff` output) compose in one pass: a huge edit transforms well inside the time limit.
    @Test func aLargeAscendingEditTransformsQuickly() throws {
        let base = String(repeating: "ab\n", count: 50_000)
        let a = (0..<50_000).map { op($0 * 4, 1, "XY") }
        let b = (0..<50_000).map { op($0 * 4 + 2, 0, "!") }
        let result = try converge(base, a, b, alice, bob)
        #expect(result == String(repeating: "XYb!\n", count: 50_000))
    }

    @Test func outOfOrderEditsPastTheCapAreRefused() throws {
        let base = String(repeating: "a", count: 2000)
        let descending = (0...TextOT.maxUnorderedOps).map { op(TextOT.maxUnorderedOps - $0, 0, "x") }
        #expect(throws: TextOpError.tooManyOps) { try TextOT.transform(descending, by: alice, [], by: bob) }
        #expect(throws: TextOpError.tooManyOps) { try TextOT.transform([], by: alice, descending, by: bob) }
        let withinCap = Array(descending.dropFirst())
        _ = try converge(base, withinCap, [op(5, 3, "")], alice, bob)
    }

    /// Ops off the wire reach `transform` before any text checks them: hostile sizes are refused, never overflow.
    @Test func transformRefusesHostileRanges() {
        let huge = TextOT.maxUnits + 1
        #expect(throws: TextOpError.outOfBounds) { try TextOT.transform([op(Int.max, 0, "")], by: alice, [op(Int.max, 0, "")], by: bob) }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.transform([op(0, huge, "")], by: alice, [], by: bob) }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.transform([], by: alice, [op(-1, 0, "x")], by: bob) }
        #expect(throws: TextOpError.outOfBounds) { try TextOT.transform([], by: alice, [op(0, -1, "x")], by: bob) }
    }

    // MARK: diff

    @Test func diffRoundTripsRandomPairs() throws {
        var rng = SeededGenerator(seed: 385)
        for _ in 0..<1000 {
            let from = randomText(&rng, maxLength: 40)
            let to = rng.next() % 3 == 0 ? randomText(&rng, maxLength: 40) : try TextOT.apply(randomOps(&rng, on: from), to: from)
            let ops = TextOT.diff(from: from, to: to)
            try TextOT.validate(ops, in: from)
            #expect(Array(try TextOT.apply(ops, to: from).utf16) == Array(to.utf16), "from \(from.debugDescription) to \(to.debugDescription)")
        }
    }

    @Test func diffEditsOnlyTheChangedCharacters() {
        let from = "one\ntwo\nthree\nfour\n"
        let to = "one\ntwO\nthree\nfour\nfive\n"
        #expect(TextOT.diff(from: from, to: to) == [op(6, 1, "O"), op(19, 0, "five\n")])
        #expect(TextOT.diff(from: "same", to: "same").isEmpty)
        #expect(TextOT.diff(from: "", to: "x") == [op(0, 0, "x")])
        #expect(TextOT.diff(from: "x", to: "") == [op(0, 1, "")])
    }

    @Test func diffNeverSplitsASurrogatePairOrCRLF() {
        // 😀 and 😁 share their high surrogate; the op still replaces the whole scalar.
        #expect(TextOT.diff(from: "a😀b", to: "a😁b") == [op(1, 2, "😁")])
        #expect(TextOT.diff(from: "a\r\nb", to: "a\nb") == [op(1, 2, "\n")])
        // Canonically equal but different units: the diff keeps the exact units of `to`.
        #expect(TextOT.diff(from: "\u{E9}", to: "e\u{301}") == [op(0, 1, "e\u{301}")])
    }

    @Test func diffOfALargeRewriteStillRoundTrips() throws {
        var rng = SeededGenerator(seed: 4)
        let from = (0..<3000).map { _ in randomText(&rng, maxLength: 20) + "\n" }.joined()
        let to = (0..<3000).map { _ in randomText(&rng, maxLength: 20) + "\n" }.joined()
        let ops = TextOT.diff(from: from, to: to)
        #expect(Array(try TextOT.apply(ops, to: from).utf16) == Array(to.utf16))
    }

    // MARK: undo

    @Test func invertRestoresTheText() throws {
        let ops = [op(0, 1, "H"), op(5, 0, " world"), op(2, 2, "")]
        let after = try TextOT.apply(ops, to: "hello")
        #expect(after == "Heo world")
        let inverse = try TextOT.invert(ops, appliedTo: "hello")
        #expect(try TextOT.apply(inverse, to: after) == "hello")
        #expect(throws: TextOpError.outOfBounds) { try TextOT.invert([op(9, 0, "x")], appliedTo: "hello") }
    }

    @Test func undoOfOwnOpAfterAConcurrentForeignOp() throws {
        let base = "hello"
        let mine = [op(5, 0, " world")]
        let afterMine = try TextOT.apply(mine, to: base)
        let foreign = [op(0, 1, "J"), op(0, 0, "Oh, ")]
        let current = try TextOT.apply(foreign, to: afterMine)
        #expect(current == "Oh, Jello world")
        let inverse = try TextOT.invert(mine, appliedTo: base)
        let (undo, _) = try TextOT.transform(inverse, by: alice, foreign, by: bob)
        #expect(try TextOT.apply(undo, to: current) == "Oh, Jello")
    }

    @Test func undoAfterAForeignEditInsideMyInsertKeepsTheForeignText() throws {
        let mine = [op(0, 0, "abc")]
        let foreign = [op(1, 0, "X")]
        let current = try TextOT.apply(foreign, to: TextOT.apply(mine, to: ""))
        let (undo, _) = try TextOT.transform(try TextOT.invert(mine, appliedTo: ""), by: alice, foreign, by: bob)
        #expect(try TextOT.apply(undo, to: current) == "X")
    }

    /// Several later edits by different writers: the inverse goes through each in turn with its author.
    @Test func undoThroughLaterEditsOfSeveralAuthors() throws {
        let mine = [op(2, 0, "M")]
        let afterMine = try TextOT.apply(mine, to: "ab")
        let fromBob = [op(3, 0, "B")]
        let fromDisk = [op(0, 0, "D"), op(4, 0, "d")]
        let current = try TextOT.apply(fromDisk, to: TextOT.apply(fromBob, to: afterMine))
        #expect(current == "DabMdB")
        var undo = try TextOT.invert(mine, appliedTo: "ab")
        for (later, author) in [(fromBob, bob), (fromDisk, TextAuthor.disk)] {
            undo = try TextOT.transform(undo, by: alice, later, by: author).0
        }
        #expect(try TextOT.apply(undo, to: current) == "DabdB")
    }

    /// An inverse is derived, not authored: it may split a CRLF its edit joined, and `apply` takes it.
    @Test func undoOfAnEditThatJoinedACRLF() throws {
        let mine = [op(1, 1, "")]
        let after = try TextOT.apply(mine, to: "\rx\n")
        #expect(after == "\r\n")
        let inverse = try TextOT.invert(mine, appliedTo: "\rx\n")
        #expect(throws: TextOpError.splitsLineEnding) { try TextOT.validate(inverse, in: after) }
        #expect(try TextOT.apply(inverse, to: after) == "\rx\n")
    }

    // MARK: random input

    private static let alphabet: [String] = ["a", "b", "c", "\n", "\r\n", "😀", "é", " "]

    private func randomText(_ rng: inout SeededGenerator, maxLength: Int) -> String {
        let count = Int(rng.next() % UInt64(maxLength + 1))
        return (0..<count).map { _ in Self.alphabet[Int(rng.next() % UInt64(Self.alphabet.count))] }.joined()
    }

    /// 0-3 ordered ops, each on character boundaries of the text it applies to.
    private func randomOps(_ rng: inout SeededGenerator, on base: String) -> [TextOp] {
        var text = base
        var ops: [TextOp] = []
        for _ in 0..<Int(rng.next() % 4) {
            let bounds = characterBoundaries(text)
            let start = bounds[Int(rng.next() % UInt64(bounds.count))]
            let ends = bounds.filter { $0 >= start }
            let end = ends[Int(rng.next() % UInt64(ends.count))]
            let insert = rng.next() % 3 == 0 ? "" : randomText(&rng, maxLength: 3)
            let next = op(start, end - start, insert)
            ops.append(next)
            text = (try? TextOT.apply([next], to: text)) ?? text
        }
        return ops
    }

    private func characterBoundaries(_ text: String) -> [Int] {
        var offsets = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            offsets.append(offset)
        }
        return offsets
    }
}

/// SplitMix64: a fixed seed gives the same inputs every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
