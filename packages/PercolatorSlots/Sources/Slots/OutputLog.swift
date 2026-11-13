import Foundation

/// Bounded record of a job's recent output for the hang report: the last `maxLines` lines within `maxBytes` (each line
/// capped at `maxLineBytes`), one pending partial line per source (stdout/stderr pipes split lines independently), and
/// the tests/suites started but not finished, parsed from every complete line as it streams (not only the kept tail).
public struct OutputLog: Sendable {
    public static let defaultMaxLines = 200
    public static let defaultMaxBytes = 64 * 1024
    public static let maxLineBytes = 4096

    public struct Summary: Sendable, Equatable {
        /// Oldest first, ANSI stripped; a partial last line (no trailing newline) included.
        public var lines: [String]
        /// Lines evicted before `lines` (older output dropped).
        public var dropped: Int
        /// Most recent start first.
        public var unfinishedTests: [String]
        public var unfinishedSuites: [String]
        /// Lines reporting a Swift Testing time limit (`Time limit was exceeded`) seen so far.
        public var timeLimitHits = 0
    }

    /// Swift Testing's issue text when a test's `.timeLimit` cancels it.
    static let timeLimitMarker = Array("Time limit was exceeded".utf8)

    let maxLines: Int
    let maxBytes: Int
    private var ring: [[UInt8]] = []
    private var first = 0  // index of the oldest kept line in `ring`
    private var keptBytes = 0
    private var dropped = 0
    private var pending: [Int: [UInt8]] = [:]
    private var truncated: Set<Int> = []
    private var progress = TestProgress()
    /// Complete lines reporting a time limit so far (`Summary.timeLimitHits` also counts a pending partial line).
    public private(set) var timeLimitHits = 0

    public init(maxLines: Int = defaultMaxLines, maxBytes: Int = defaultMaxBytes) {
        self.maxLines = max(1, maxLines)
        self.maxBytes = max(1, maxBytes)
    }

    public mutating func feed(_ data: UnsafeRawBufferPointer, source: Int = 0) {
        var start = 0
        while start < data.count {
            guard let newline = data[start...].firstIndex(of: 0x0A) else {
                appendPending(data[start...], source: source)
                return
            }
            appendPending(data[start..<newline], source: source)
            completeLine(source: source)
            start = newline + 1
        }
    }

    public mutating func feed(_ bytes: [UInt8], source: Int = 0) {
        bytes.withUnsafeBytes { feed($0, source: source) }
    }

    private mutating func appendPending(_ part: Slice<UnsafeRawBufferPointer>, source: Int) {
        guard !part.isEmpty else { return }
        var line = pending.removeValue(forKey: source) ?? []
        let room = Self.maxLineBytes - line.count
        if room < part.count { truncated.insert(source) }
        if room > 0 { line.append(contentsOf: part.prefix(room)) }
        pending[source] = line
    }

    private mutating func completeLine(source: Int) {
        var line = pending.removeValue(forKey: source) ?? []
        if truncated.remove(source) != nil { line += Array(" …".utf8) }
        progress.consume(line)
        if TestProgress.contains(line, Self.timeLimitMarker) { timeLimitHits += 1 }
        ring.append(line)
        keptBytes += line.count
        while ring.count - first > maxLines || (keptBytes > maxBytes && ring.count - first > 1) {
            keptBytes -= ring[first].count
            ring[first] = []
            first += 1
            dropped += 1
        }
        if first >= 256, first * 2 >= ring.count {
            ring.removeFirst(first)
            first = 0
        }
    }

    /// The kept lines plus pending partial lines (as if each ended now), and the unfinished tests (≤ `limit` each).
    public func summary(limit: Int = 10) -> Summary {
        var copy = self
        for source in pending.keys.sorted() { copy.completeLine(source: source) }
        return Summary(
            lines: copy.ring[copy.first...].map(TerminalText.clean),
            dropped: copy.dropped,
            unfinishedTests: copy.progress.unfinished(.test, limit: limit),
            unfinishedSuites: copy.progress.unfinished(.suite, limit: limit),
            timeLimitHits: copy.timeLimitHits
        )
    }
}

/// Tests and suites started but not finished, from Swift Testing (`◇ Test foo() started.`, `✔ Test foo() passed after …`,
/// `✘ … failed after …`, `➜ … skipped`, same for `Suite`) and XCTest / xcodebuild (`Test Case '-[M.C t]' started.`,
/// `… passed (…)`/`failed`/`skipped`, `Test Suite '…' started at …`) lines. Bounded: at most `maxTracked` open names
/// (the oldest start evicted).
public struct TestProgress: Sendable {
    public enum Kind: Sendable { case test, suite }

    static let maxTracked = 512

    private struct Key: Hashable {
        var kind: Kind
        var name: String
    }

    private var open: [Key: (count: Int, lastStart: UInt64)] = [:]
    private var counter: UInt64 = 0

    public init() {}

    public mutating func consume(_ line: [UInt8]) {
        // Cheap filter before decoding: every recognized line contains "Test " or "Suite ".
        guard Self.contains(line, Self.testWord) || Self.contains(line, Self.suiteWord) else { return }
        consume(line: TerminalText.clean(line))
    }

    public mutating func consume(line: String) {
        if let (kind, name, started) = Self.xctest(line) {
            if started {
                start(Key(kind: kind, name: name))
            } else {
                finish([Key(kind: kind, name: name)])
            }
        } else if let (kind, rest) = Self.swiftTesting(line) {
            if rest.hasSuffix(" started.") {
                start(Key(kind: kind, name: String(rest.dropLast(" started.".count))))
            } else if let name = finish(Self.finishCandidates(rest).map { Key(kind: kind, name: $0) }), kind == .test {
                finishCases(of: name)
            }
        }
    }

    public func unfinished(_ kind: Kind, limit: Int = 10) -> [String] {
        open.filter { $0.key.kind == kind }.sorted { $0.value.lastStart > $1.value.lastStart }.prefix(max(0, limit)).map(\.key.name)
    }

    private mutating func start(_ key: Key) {
        counter += 1
        open[key] = ((open[key]?.count ?? 0) + 1, counter)
        if open.count > Self.maxTracked, let oldest = open.min(by: { $0.value.lastStart < $1.value.lastStart })?.key {
            open[oldest] = nil
        }
    }

    /// Finishes the first candidate that is open (a finish without a start is ignored); its name, if any.
    @discardableResult
    private mutating func finish(_ candidates: [Key]) -> String? {
        guard let key = candidates.first(where: { open[$0] != nil }), let entry = open[key] else { return nil }
        open[key] = entry.count > 1 ? (entry.count - 1, entry.lastStart) : nil
        return key.name
    }

    /// Closes the open cases of a finished parameterized test: `swift test` prints `Test case passing … to <test> started.`
    /// per case but no finish line for a passing one.
    private mutating func finishCases(of test: String) {
        let suffix = " to " + test
        for key in open.keys where key.kind == .test && key.name.hasPrefix("case passing ") && key.name.hasSuffix(suffix) {
            open[key] = nil
        }
    }

    /// `Test Case '<name>' started…` / `passed|failed|skipped…` (also xcodebuild's `Test case`), `Test Suite '<name>' …`.
    static func xctest(_ line: String) -> (Kind, String, Bool)? {
        for (prefix, kind) in [("Test Case '", Kind.test), ("Test case '", .test), ("Test Suite '", .suite)] {
            guard let open = line.range(of: prefix), let close = line.range(of: "' ", range: open.upperBound..<line.endIndex) else {
                continue
            }
            let name = String(line[open.upperBound..<close.lowerBound])
            let verb = line[close.upperBound...]
            if verb.hasPrefix("started") { return (kind, name, true) }
            if verb.hasPrefix("passed") || verb.hasPrefix("failed") || verb.hasPrefix("skipped") { return (kind, name, false) }
        }
        return nil
    }

    /// `<symbol> Test <rest>` / `<symbol> Suite <rest>`: the kind and `<rest>`. `swift test` puts two spaces after the
    /// symbol (an SF Symbol), so any run of them counts.
    static func swiftTesting(_ line: String) -> (Kind, Substring)? {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let rest = trimmed[space...].drop { $0 == " " }
        if rest.hasPrefix("Test ") { return (.test, rest.dropFirst(5)) }
        if rest.hasPrefix("Suite ") { return (.suite, rest.dropFirst(6)) }
        return nil
    }

    /// Possible names in `<name> passed after …` / `failed after …` / `skipped[.:]…` / `passed.`: every split at such a
    /// verb (a display name may contain one), the first open one wins.
    static func finishCandidates(_ rest: Substring) -> [String] {
        var names: [String] = []
        for verb in [" passed", " failed", " skipped"] {
            var from = rest.startIndex
            while let found = rest.range(of: verb, range: from..<rest.endIndex) {
                let after = rest[found.upperBound...]
                if after.isEmpty || after.hasPrefix(" after ") || after.hasPrefix(".") || after.hasPrefix(":") || after.hasPrefix(" with ") {
                    let name = rest[..<found.lowerBound]
                    names.append(String(name))
                    if let test = withoutCaseCount(name) { names.append(String(test)) }
                }
                from = found.upperBound
            }
        }
        return names
    }

    /// `<test> with N test case(s)` (a parameterized test's finish) → `<test>`.
    static func withoutCaseCount(_ name: Substring) -> Substring? {
        guard let with = name.range(of: " with ", options: .backwards) else { return nil }
        let tail = name[with.upperBound...]
        guard let space = tail.firstIndex(of: " "), !tail[..<space].isEmpty, tail[..<space].allSatisfy(\.isASCII),
              tail[..<space].allSatisfy(\.isNumber), ["test case", "test cases"].contains(tail[tail.index(after: space)...])
        else { return nil }
        return name[..<with.lowerBound]
    }

    private static let testWord = Array("Test ".utf8)
    private static let suiteWord = Array("Suite ".utf8)

    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count, let head = needle.first else { return false }
        var index = 0
        let last = haystack.count - needle.count
        while index <= last {
            if haystack[index] == head, haystack[index..<index + needle.count].elementsEqual(needle) { return true }
            index += 1
        }
        return false
    }
}

/// Output bytes → display text: lossy UTF-8, ANSI escapes (CSI, OSC, nF, two-byte) and other control characters (tab
/// kept) removed, carriage-return overwrites resolved to the last non-empty segment.
public enum TerminalText {
    public static func clean(_ bytes: [UInt8]) -> String {
        clean(String(decoding: bytes, as: UTF8.self))
    }

    public static func clean(_ text: String) -> String {
        var segments: [String] = [""]
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            switch scalar.value {
            case 0x1B:
                switch scalars.next()?.value {
                case 0x5B:  // CSI: parameters/intermediates up to a final byte 0x40–0x7E
                    while let next = scalars.next(), !(0x40...0x7E).contains(next.value) {}
                case 0x5D:  // OSC: up to BEL or ESC \
                    while let next = scalars.next(), next.value != 0x07 {
                        if next.value == 0x1B {
                            _ = scalars.next()
                            break
                        }
                    }
                case .some(0x20...0x2F):  // nF escape (`ESC ( B`): intermediates, then a final byte
                    while let next = scalars.next(), (0x20...0x2F).contains(next.value) {}
                default: break  // two-byte escape: both dropped
                }
            case 0x9B:  // C1 CSI
                while let next = scalars.next(), !(0x40...0x7E).contains(next.value) {}
            case 0x0D: segments.append("")
            case 0x09: segments[segments.count - 1].unicodeScalars.append(scalar)
            case 0..<0x20, 0x7F, 0x80..<0xA0: continue
            default: segments[segments.count - 1].unicodeScalars.append(scalar)
            }
        }
        return segments.last { !$0.isEmpty } ?? ""
    }
}
