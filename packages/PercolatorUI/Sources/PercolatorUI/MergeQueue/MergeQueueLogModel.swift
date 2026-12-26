import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which output to show (#1592): a landing's, or (`entry` nil) the last check of the target branch alone.
public struct MergeQueueLogRequest: Hashable, Identifiable, Sendable {
    public let project: ProjectID
    public let entry: QueuedLanding.ID?
    /// The session's name, or the target branch's.
    public let title: String
    /// What the transcript's card knows (#1607): shown until the host answers, and once it no longer keeps the landing.
    public let summary: LandingSummary?

    public init(project: ProjectID, entry: QueuedLanding.ID?, title: String, summary: LandingSummary? = nil) {
        self.project = project
        self.entry = entry
        self.title = title
        self.summary = summary
    }

    public init(_ landing: LandingSummary, title: String) {
        self.init(project: landing.projectID, entry: landing.entryID, title: title, summary: landing)
    }

    public var id: String { "\(project.description)-\(entry ?? "target")" }
}

/// A landing's steps and output, read again while it runs.
@MainActor @Observable
public final class MergeQueueLogModel {
    static let interval = Duration.seconds(2)
    /// While it waits, and after a landing: the project's own command may still print.
    static let slowInterval = Duration.seconds(10)

    public struct Part: Equatable, Identifiable, Sendable {
        public let name: String
        public let lines: [String]
        public let isCut: Bool
        /// Which of the lines ever read comes first: grows as a cut log loses its beginning, so new output is appended and a
        /// selection stays.
        public let firstLineNumber: Int
        public var id: String { name }

        init(_ part: MergeQueueLog.Part, after old: Part?) {
            var lines = part.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            // Text ending in a newline has no line after it.
            if lines.last?.isEmpty == true { lines.removeLast() }
            // Cut inside a line, most likely.
            if part.isCut == true, lines.count > 1 { lines.removeFirst() }
            name = part.name
            self.lines = lines
            isCut = part.isCut == true
            firstLineNumber = old.map { $0.firstLineNumber + Self.dropped(from: $0.lines, in: lines) } ?? 0
        }

        /// How many of `old`'s first lines `new` no longer has; all of them when the two don't overlap.
        private static func dropped(from old: [String], in new: [String]) -> Int {
            guard let first = new.first else { return old.count }
            return old.indices.first { index in
                old[index] == first && new.count >= old.count - index && new.prefix(old.count - index).elementsEqual(old[index...])
            } ?? old.count
        }
    }

    public let request: MergeQueueLogRequest
    /// Nil until first read.
    public private(set) var parts: [Part]?
    public private(set) var error: String?
    /// The host no longer has this landing: what its card knows is all there is.
    public private(set) var isGone = false
    public private(set) var summary: LandingSummary?
    /// The step whose output shows; nil: `LandingSteps.first`.
    public var picked: LandingSummary.Step.Kind?

    @ObservationIgnored private let load: @MainActor () async throws -> MergeQueueLog
    /// When to read again; nil: the output is complete.
    @ObservationIgnored private let next: @MainActor () -> Duration?
    /// The project's own command follows a landing.
    @ObservationIgnored private let runsLanded: @MainActor () -> Bool
    @ObservationIgnored private let clock: any Clock<Duration>

    init(
        request: MergeQueueLogRequest, clock: any Clock<Duration> = ContinuousClock(), next: @escaping @MainActor () -> Duration?,
        runsLanded: @escaping @MainActor () -> Bool = { false }, load: @escaping @MainActor () async throws -> MergeQueueLog
    ) {
        self.request = request
        self.clock = clock
        self.next = next
        self.runsLanded = runsLanded
        self.load = load
        summary = request.summary
    }

    public convenience init(request: MergeQueueLogRequest, store: DaemonStore) {
        self.init(
            request: request,
            next: { [weak store] in Self.next(request, in: store?.mergeQueue(of: request.project)) },
            runsLanded: { [weak store] in store?.mergeQueue(of: request.project)?.consent?.landed != nil },
            load: { [weak store] in
                guard let store else { throw ClientError.connectionClosed }
                return try await store.mergeQueueLog(request.project, entry: request.entry)
            })
    }

    static func next(_ request: MergeQueueLogRequest, in queue: ProjectMergeQueue?) -> Duration? {
        guard let entry = request.entry, let queue else { return nil }
        // One that waits, also again after a pause, runs later.
        if let live = queue.entries.first(where: { $0.id == entry }) { return live.state == .waiting ? slowInterval : interval }
        return queue.recent.contains { $0.id == entry && $0.state == .landed } ? slowInterval : nil
    }

    func steps(now: Date) -> LandingSteps {
        LandingSteps(summary, parts: Set((parts ?? []).map(\.name)), runsLanded: runsLanded(), now: now)
    }

    func part(of kind: LandingSummary.Step.Kind) -> Part? {
        LandingSteps.part(kind).flatMap { name in parts?.first { $0.name == name } }
    }

    /// Until cancelled or nothing more can come: one more read after a run, for its last lines.
    public func follow() async {
        while !Task.isCancelled {
            let next = next()
            await read()
            guard let next else { return }
            do { try await clock.sleep(for: next) } catch { return }
        }
    }

    private func read() async {
        do {
            let log = try await load()
            let read = log.parts.map { part in Part(part, after: parts?.first { $0.name == part.name }) }
            if read != parts { parts = read }
            if let read = log.summary, read != summary { summary = read }
            error = nil
        } catch is CancellationError {
        } catch let refusal as ProtocolError where refusal.code == .notFound && request.summary != nil {
            isGone = true
        } catch {
            // What was read stays: a lost connection doesn't take it away.
            if parts == nil { self.error = ErrorMessage.text(for: error) }
        }
    }
}
