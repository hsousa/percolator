import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// What fseventsd delivered under a real-FSEvents test's folders: a second, unfiltered stream beside the watcher under
/// test. It is the test's only evidence of whose fault a missing callback is: a path seen here that the watcher never
/// reported is the watcher's bug (filter, debounce, wiring); a path never seen here is fseventsd delivering nothing,
/// which under a loaded machine lasts a minute and more (#588, #655) and says nothing about our code.
final class RawFSEvents: Sendable {
    private final class Log: Sendable {
        let paths = Mutex<[String]>([])
    }

    private let log = Log()
    private let handle: FSEventsWatcher

    /// Watches `root` and `others` (folders outside it) and returns once the stream's start has run.
    init(_ root: URL, _ others: URL...) async {
        let log = log
        handle = FSEventsWatcher(
            root: root, gitDirs: others, latency: 0.05,
            isRelevant: { path in
                log.paths.withLock { $0.append(path) }
                return false
            },
            onChange: { _ in }
        )
        await handle.started()
    }

    func stop() { handle.stop() }

    /// How many events named `url` so far (FSEvents reports canonical paths).
    func sightings(of url: URL) -> Int {
        let path = url.deletingLastPathComponent().canonicalized.appending(path: url.lastPathComponent).path
        return log.paths.withLock { paths in paths.count { $0 == path } }
    }

    var summary: String {
        let (last, total) = log.paths.withLock { ($0.suffix(5), $0.count) }
        return "raw events: \(last) (\(total) total), raw stream watching: \(handle.isWatching)"
    }
}

/// The wait every positive real-FSEvents check goes through. One write is never enough and no fixed wait is load-proof:
/// measured under two parallel Core lanes (#655), a started stream's first event came up to 25 s late, the events of
/// earlier writes were often never delivered at all, and whole runs saw nothing for 60 s on either stream.
enum FSEventsWait {
    enum Outcome: Equatable {
        /// The watcher under test reported the change.
        case reported
        /// fseventsd delivered the path (the raw stream saw it) and the watcher still said nothing (for `grace`, or until
        /// the test's time limit): a bug.
        case missed
        /// fseventsd delivered nothing for the path within `limit`: the run can't judge the watcher.
        case undelivered
    }

    /// Calls `write(attempt)` until `reported` holds (re-checked every 10 ms, `waitFor`). Before the raw stream's first
    /// sighting it writes every `steady` (a dropped write costs little) for at most `limit`: that deadline only ever ends
    /// the check as `undelivered` (no judgement), never as a failure. From the sighting on the watcher has `grace` (nil:
    /// until the test's time limit, so a loaded machine can't turn a late report into a miss), and the gap doubles from
    /// 1 s to 8 s: events now arrive, and each one restarts a debounced watcher's window.
    static func outcome(
        limit: Duration = .seconds(90), grace: Duration? = nil, steady: Duration = .milliseconds(500),
        sightings: () -> Int, write: (Int) throws -> Void, until reported: () -> Bool
    ) async throws -> Outcome {
        let clock = ContinuousClock()
        let began = clock.now, baseline = sightings()
        var seenAt: ContinuousClock.Instant?
        var attempt = 0, gap = steady, nextWrite = began
        var outcome: Outcome?
        _ = try await waitFor {
            if reported() {
                outcome = .reported
                return true
            }
            let now = clock.now
            if let seenAt {
                if let grace, now - seenAt >= grace {
                    outcome = .missed
                    return true
                }
            } else if sightings() > baseline {
                seenAt = now
                gap = .seconds(1)
                nextWrite = now + gap
            } else if now - began >= limit {
                outcome = .undelivered
                return true
            }
            if now >= nextWrite {
                try write(attempt)
                attempt += 1
                if seenAt != nil { gap = min(gap * 2, .seconds(8)) }
                nextWrite = clock.now + gap
            }
            return false
        }
        // Cut off by the time limit: a miss once fseventsd delivered the path, else still nothing to judge.
        return outcome ?? (seenAt != nil ? .missed : .undelivered)
    }

    /// True when the watcher reported `url` changing. False ends the test: either an issue was recorded (`missed`), or a
    /// known intermittent one (`undelivered`: nothing to judge, the run stays green).
    static func reports(
        _ url: URL, witness: RawFSEvents, limit: Duration = .seconds(90),
        write: (Int) throws -> Void, until reported: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Bool {
        let outcome = try await outcome(
            limit: limit, sightings: { witness.sightings(of: url) }, write: write, until: reported
        )
        switch outcome {
        case .reported:
            return true
        case .missed:
            Issue.record(
                "fseventsd delivered \(url.lastPathComponent) but the watcher reported nothing; \(witness.summary)",
                sourceLocation: sourceLocation
            )
            return false
        case .undelivered:
            withKnownIssue("fseventsd under load, not the watcher (#655)", isIntermittent: true, sourceLocation: sourceLocation) {
                Issue.record(
                    "fseventsd delivered nothing for \(url.lastPathComponent) in \(limit); \(witness.summary)",
                    sourceLocation: sourceLocation
                )
            }
            return false
        }
    }
}

/// Counts a watcher's callbacks and waits on them by condition, never by a fixed pause (#188).
final class WatchCounter: Sendable {
    private let changes = Atomic<Int>(0)

    var count: Int { changes.load(ordering: .relaxed) }

    func record() { changes.add(1, ordering: .relaxed) }

    /// Rewrites `url` (an atomic save, or in place) until a callback past `previous` arrives: `FSEventsWait.reports`.
    func reports(
        rewriting url: URL, past previous: Int, atomically: Bool = true, witness: RawFSEvents,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Bool {
        try await FSEventsWait.reports(
            url, witness: witness, write: { try "{\"w\": \($0)}".write(to: url, atomically: atomically, encoding: .utf8) },
            until: { self.count > previous }, sourceLocation: sourceLocation
        )
    }

    /// True once `write` brings no change within `window`, each attempt from a freshly settled count. Late events for
    /// earlier writes (the priming loop's, queued behind a slow stream start) can still arrive after `settled()`'s quiet
    /// period and would read as this write's, so it tries up to `attempts` times; a watcher that reports the write fails
    /// every attempt. Accepted cost: a broken filter whose event takes longer than `window` every time would pass, which a
    /// single attempt allowed too.
    func staysQuiet(after write: () throws -> Void, window: Duration = .milliseconds(1500), attempts: Int = 3) async throws -> Bool {
        for _ in 0 ..< attempts {
            let baseline = try await settled()
            try write()
            if await staysFalse(for: window, { self.count != baseline }) { return true }
        }
        return false
    }

    /// The count once no change has arrived for `quiet` (late events for earlier writes). No deadline of its own
    /// (`waitFor`): the test's time limit bounds a stream that never goes quiet.
    func settled(quiet: Duration = .seconds(2)) async throws -> Int {
        var last = count
        _ = try await waitFor {
            try await Task.sleep(for: quiet)
            let current = count
            defer { last = current }
            return current == last
        }
        return last
    }
}
