import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// The run's timeline (#705): buffers events, samples and output lines (relays feed bytes, regular-file fd 1/2 are
/// re-read from their size at admission) and writes them every `Timeline.flushInterval` on its own thread. Disk I/O
/// (writes, file reads) happens outside the buffer lock, so relays never wait on it. Any write failure prints one note
/// and turns the recorder off (nothing is buffered after); it never changes the run. `finish` hands the last events to
/// the thread and waits at most `finishWait` (the exit never hangs on the timeline).
final class TimelineRecorder: Sendable {
    static let finishWait: Double = 2
    /// Followed regular-file output read per flush; the final flush reads up to `finalReadBytes` more.
    static let readBytes = 1 << 20
    static let finalReadBytes = 64 << 20

    private struct Buffer {
        var events: [TimelineEvent] = []
        var samples: [TimelineSample] = []
        var lines = TimelineLines()
        var final: [TimelineEvent]?
    }

    private struct FollowedFile {
        var fd: Int32
        var offset: Int64
        var source: Int
    }

    let id: String
    let sampleInterval: Double
    private let store: TimelineStore
    private let buffer = Mutex(Buffer())
    /// Only the flush thread reads them (after `follow`, before the thread's end).
    private let files = Mutex<[FollowedFile]>([])
    private let writer: Mutex<TimelineWriter?>
    private let active = Atomic<Bool>(true)
    private let wake = DispatchSemaphore(value: 0)
    private let done = DispatchSemaphore(value: 0)
    private let finished = Atomic<Bool>(false)

    private init(writer: TimelineWriter, store: TimelineStore, sampleInterval: Double) {
        id = writer.dir.lastPathComponent
        self.store = store
        self.sampleInterval = sampleInterval
        self.writer = Mutex(writer)
    }

    /// Creates the ticket's timeline and starts flushing (the thread prunes first, when due); nil when off or not
    /// creatable (one stderr note).
    static func start(root: URL, ticket: Ticket, startedAt: Date, environment: [String: String]) -> TimelineRecorder? {
        guard Timeline.isEnabled(environment) else { return nil }
        let store = TimelineStore(root: root)
        let writer: TimelineWriter
        do {
            writer = try store.create(
                meta: TimelineMeta(ticket: ticket, startedAt: startedAt, parent: Timeline.parent(environment)),
                segmentBytes: Timeline.segmentBytes(environment)
            )
        } catch {
            Console.error(unavailable(error))
            return nil
        }
        let recorder = TimelineRecorder(writer: writer, store: store, sampleInterval: Timeline.sampleInterval(environment))
        recorder.event(TimelineEvent(at: ticket.enqueuedAt, kind: .queued))
        let thread = Thread { [recorder] in recorder.run() }
        thread.name = "xcslot.timeline"
        thread.start()
        return recorder
    }

    static func unavailable(_ error: any Error) -> String { "xcslot: timeline unavailable (\(error.reason)), continuing without it" }

    func event(_ event: TimelineEvent) {
        guard active.load(ordering: .relaxed) else { return }
        buffer.withLock { $0.events.append(event) }
    }

    func sample(_ sample: TimelineSample) {
        guard active.load(ordering: .relaxed) else { return }
        buffer.withLock { $0.samples.append(sample) }
    }

    /// Output bytes from a relay (`source` = its destination fd).
    func feed(_ data: UnsafeRawBufferPointer, source: Int) {
        guard active.load(ordering: .relaxed) else { return }
        buffer.withLock { $0.lines.feed(data, source: source) }
    }

    /// The failed tests parsed so far (complete once `finish` returned within its wait); nil once the recorder turned off.
    var failedTests: FailedTests? {
        guard active.load(ordering: .relaxed) else { return nil }
        return buffer.withLock { $0.lines.failedTests }
    }

    /// Regular-file fd 1/2: what is appended from `startSize` on is read back on each flush (reopened read-only by path).
    func follow(files followed: [(fd: Int32, startSize: Int64)]) {
        var opened: [FollowedFile] = []
        for file in followed {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(file.fd, F_GETPATH, &path) == 0 else { continue }
            let reader = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            if reader >= 0 { opened.append(FollowedFile(fd: reader, offset: file.startSize, source: 100 + Int(file.fd))) }
        }
        files.withLock { $0 += opened }
    }

    /// Writes `events` last (e.g. `exit`), stops the thread and closes the timeline; waits at most `finishWait`.
    /// Idempotent (later calls do nothing).
    func finish(_ events: [TimelineEvent]) {
        guard !finished.exchange(true, ordering: .acquiringAndReleasing) else { return }
        buffer.withLock { $0.final = events }
        wake.signal()
        _ = done.wait(timeout: .now() + .nanoseconds(Int(Self.finishWait * 1e9)))
    }

    // MARK: - Thread

    private func run() {
        try? store.pruneIfDue(now: Date())
        while true {
            _ = wake.wait(timeout: .now() + .nanoseconds(Int(Timeline.flushInterval * 1e9)))
            if flush() { break }
        }
        writer.withLock { $0?.close() }
        files.withLock { all in
            for file in all { _ = Darwin.close(file.fd) }
            all = []
        }
        done.signal()
    }

    /// One write of everything buffered; true once the final events were written (or writing failed).
    private func flush() -> Bool {
        let last = buffer.withLock { $0.final != nil }
        let (unread, chunks) = readFiles(budget: Self.readBytes + (last ? Self.finalReadBytes : 0))
        let (events, samples, batch, final) = buffer.withLock { buffer in
            for chunk in chunks { chunk.bytes.withUnsafeBytes { buffer.lines.feed($0, source: chunk.source) } }
            if buffer.final != nil { buffer.lines.finishPartials() }
            let batch = buffer.lines.drain()
            defer {
                buffer.events = []
                buffer.samples = []
            }
            return (buffer.events, buffer.samples, batch, buffer.final)
        }
        var derived = batch.events(at: Date())
        if final != nil, unread > 0 {
            derived.append(TimelineEvent(at: Date(), kind: .truncated, message: "\(unread) bytes of output not read"))
        }
        let ordered = (events + derived).enumerated()
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element) + (final ?? [])
        do {
            try writer.withLock { writer in
                try writer?.append(lines: batch.lines)
                try writer?.append(samples: samples)
                try writer?.append(events: ordered)
            }
        } catch {
            active.store(false, ordering: .relaxed)
            buffer.withLock { $0 = Buffer() }
            BoundedStderr(wall: 1).write(Self.unavailable(error))
            return true
        }
        return final != nil
    }

    /// What each followed file gained since the last read (from 0 again when it shrank: rewritten), at most `budget`
    /// bytes per file, and how many bytes stay unread.
    private func readFiles(budget: Int) -> (unread: Int64, chunks: [(source: Int, bytes: [UInt8])]) {
        files.withLock { all in
            var chunks: [(source: Int, bytes: [UInt8])] = []
            var unread: Int64 = 0
            for index in all.indices {
                var info = stat()
                guard fstat(all[index].fd, &info) == 0 else { continue }
                let size = Int64(info.st_size)
                var offset = size < all[index].offset ? 0 : all[index].offset
                var bytes = [UInt8](repeating: 0, count: Int(min(Int64(budget), max(0, size - offset))))
                var filled = 0
                while filled < bytes.count {
                    let fd = all[index].fd
                    let count = bytes.withUnsafeMutableBytes { raw in
                        raw.baseAddress.map { pread(fd, $0 + filled, raw.count - filled, off_t(offset)) } ?? 0
                    }
                    if count <= 0 { break }
                    filled += count
                    offset += Int64(count)
                }
                all[index].offset = offset
                unread += max(0, size - offset)
                if filled > 0 { chunks.append((all[index].source, Array(bytes.prefix(filled)))) }
            }
            return (unread, chunks)
        }
    }
}
