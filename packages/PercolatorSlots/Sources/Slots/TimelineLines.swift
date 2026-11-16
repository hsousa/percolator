import Foundation

/// Output bytes -> timeline lines: split per source (stdout/stderr pipes split independently), each line capped at
/// `OutputLog.maxLineBytes` (` …` marks a cut), cleaned (`TerminalText.clean`), parsed for test transitions and time-limit
/// hits, buffered until `drain()` (at most `maxBuffered` lines: the oldest go, counted in `droppedLines`).
public struct TimelineLines: Sendable {
    public struct Batch: Sendable, Equatable {
        public var lines: [String] = []
        public var tests: [TestProgress.Transition] = []
        public var timeLimitHits = 0
        /// Lines dropped from the buffer since the last drain (writer stalled).
        public var droppedLines = 0

        /// The timeline events this batch derives, all at `at` (its flush time): one per test transition and per
        /// time-limit hit, plus a `truncated` event naming dropped lines.
        public func events(at: Date) -> [TimelineEvent] {
            var events = tests.map { TimelineEvent(at: at, test: $0) }
            events += Array(repeating: TimelineEvent(at: at, kind: .timeLimit), count: timeLimitHits)
            if droppedLines > 0 { events.append(TimelineEvent(at: at, kind: .truncated, message: "\(droppedLines) output lines dropped")) }
            return events
        }
    }

    public static let defaultMaxBuffered = 50_000

    let maxBuffered: Int
    private var splitter = LineSplitter()
    private var progress = TestProgress()
    private var batch = Batch()
    /// Every failed test of the run so far (kept across drains; the run history records it, #759).
    public private(set) var failedTests = FailedTests()

    public init(maxBuffered: Int = TimelineLines.defaultMaxBuffered) {
        self.maxBuffered = max(1, maxBuffered)
    }

    public mutating func feed(_ data: UnsafeRawBufferPointer, source: Int) {
        for line in splitter.feed(data, source: source) { complete(line) }
    }

    public mutating func feed(_ bytes: [UInt8], source: Int = 0) {
        bytes.withUnsafeBytes { feed($0, source: source) }
    }

    /// Completes every pending partial line (the child exited).
    public mutating func finishPartials() {
        for line in splitter.flush() { complete(line) }
    }

    public mutating func drain() -> Batch {
        trim(to: maxBuffered)
        defer { batch = Batch() }
        return batch
    }

    private mutating func complete(_ line: [UInt8]) {
        let transitions = progress.consume(line)
        for transition in transitions { failedTests.add(transition) }
        batch.tests += transitions
        if TestProgress.contains(line, OutputLog.timeLimitMarker) { batch.timeLimitHits += 1 }
        batch.lines.append(TerminalText.clean(line))
        // In bulk at twice the bound: a stalled writer costs O(1) per line, not a shift of the whole buffer.
        if batch.lines.count >= 2 * maxBuffered || batch.tests.count >= 2 * maxBuffered { trim(to: maxBuffered) }
    }

    /// Keeps the newest `count` lines (and test transitions; tests past `Timeline.maxTestEvents` are dropped anyway).
    private mutating func trim(to count: Int) {
        if batch.tests.count > count { batch.tests.removeFirst(batch.tests.count - count) }
        guard batch.lines.count > count else { return }
        let excess = batch.lines.count - count
        batch.lines.removeFirst(excess)
        batch.droppedLines += excess
    }
}

/// The distinct tests (not suites) a run reported failed, first `maxNames` names in failure order, plus how many failed
/// in all (#759: run history keeps them so flaky tests can be counted).
public struct FailedTests: Sendable, Equatable {
    public static let maxNames = 20

    public private(set) var names: [String] = []
    public private(set) var count = 0
    private var seen: Set<String> = []

    public init() {}

    public mutating func add(_ transition: TestProgress.Transition) {
        guard transition.kind == .test, transition.result == .failed, seen.insert(transition.name).inserted else { return }
        count += 1
        if names.count < Self.maxNames { names.append(transition.name) }
    }
}

/// Rotation of the output segments: lines go to `output.<index>` until the next line would push it past `limit` (a
/// line alone in a segment may exceed it), then `index` + 1; segments older than the newest `keep` are deleted.
public struct OutputSegments: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case append(index: Int, Data)
        case delete(index: Int)
    }

    public private(set) var index = 0
    public private(set) var size = 0
    let limit: Int
    let keep: Int

    public init(limit: Int = Timeline.segmentBytes, keep: Int = Timeline.keptSegments) {
        self.limit = max(1, limit)
        self.keep = max(1, keep)
    }

    /// The writes for `lines` (each + newline): appends coalesced per segment, a delete right after the rotation that
    /// makes a segment fall out of the newest `keep`.
    public mutating func place(_ lines: [String]) -> [Action] {
        var actions: [Action] = []
        var chunk = Data()
        for line in lines {
            let bytes = Data((line + "\n").utf8)
            if size > 0, size + bytes.count > limit {
                if !chunk.isEmpty { actions.append(.append(index: index, chunk)) }
                chunk = Data()
                index += 1
                size = 0
                if index - keep >= 0 { actions.append(.delete(index: index - keep)) }
            }
            chunk += bytes
            size += bytes.count
        }
        if !chunk.isEmpty { actions.append(.append(index: index, chunk)) }
        return Self.deletesAfterAppends(actions)
    }

    /// A rotation's delete goes after the first append to the new segment (readers never see neither segment).
    private static func deletesAfterAppends(_ actions: [Action]) -> [Action] {
        var ordered: [Action] = []
        var pendingDelete: Action?
        for action in actions {
            switch action {
            case .delete: pendingDelete = action
            case .append:
                ordered.append(action)
                if let delete = pendingDelete {
                    ordered.append(delete)
                    pendingDelete = nil
                }
            }
        }
        if let pendingDelete { ordered.append(pendingDelete) }
        return ordered
    }

    public static func fileName(_ index: Int) -> String { "output.\(index)" }

    public static func parseIndex(_ name: String) -> Int? {
        guard name.hasPrefix("output.") else { return nil }
        let digits = name.dropFirst("output.".count)
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return Int(digits)
    }
}
