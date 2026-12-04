import Foundation

/// Handles one decoded request. Implementations never throw: a failure is an `ok: false` reply. A handler must be
/// cancellable or non-blocking: at stdin EOF in-flight handlers are cancelled and abandoned, never awaited.
public protocol WorkerOps: Sendable {
    func handle(_ request: WorkerRequest) async -> WorkerReply
}

/// The NDJSON loop: one request per stdin line, one reply line on stdout, in arrival order (requests are handled one
/// at a time, each in its own child task). Returns when stdin hit EOF (the daemon is gone or stopped us) and the
/// remaining work drained or `eofGrace` ran out (leftover handlers are cancelled and abandoned: a hung handler must
/// not keep the worker alive, so `main` calls `exit(0)` after `run`), or when stdout can no longer be written. Events (`ReplyWriter.emit`) share the
/// channel with replies, one line each.
///
/// The reader never blocks on backpressure, so EOF is always observed. Memory is bounded instead: at most
/// `maxQueued` requests wait behind the in-flight one; any further request is answered at once with `ok:false`
/// "worker busy" under its own id (out of arrival order) and not queued.
public enum WorkerLoop {
    public static let maxLineBytes = 32 << 20
    public static let maxQueued = 64

    private enum Event: Sendable {
        case line(LineSplitter.Line)
        case eof
        case done(WorkerReply)
        case graceExpired
    }

    private enum Work {
        case handle(WorkerRequest)
        case reply(WorkerReply)
    }

    public static func run(
        input: FileHandle,
        output: FileHandle,
        writer: ReplyWriter? = nil,
        ops: some WorkerOps,
        maxLineBytes: Int = WorkerLoop.maxLineBytes,
        eofGrace: Duration = .milliseconds(500),
        log: @escaping @Sendable (String) -> Void = WorkerLoop.logToStandardError
    ) async {
        let control = ReaderControl()
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.onTermination = { _ in control.stop() }
        startReader(handle: input, maxLineBytes: maxLineBytes, control: control, log: log) { continuation.yield($0) }
        defer { control.stop() }

        let channel = writer ?? ReplyWriter(output, log: log)
        let decoder = JSONDecoder()
        var queue: [Work] = []
        var inFlight: Task<Void, Never>?
        var eof = false
        /// The EOF grace timer: ended with the loop (work that drains early leaves no sleeper behind).
        var grace: Task<Void, Never>?
        defer { grace?.cancel() }

        func write(_ reply: WorkerReply) -> Bool { channel.write(reply) }
        /// Starts queued work until a handler is in flight. False when stdout failed.
        func pump() -> Bool {
            while inFlight == nil, !queue.isEmpty {
                switch queue.removeFirst() {
                case .reply(let reply):
                    if !write(reply) { return false }
                case .handle(let request):
                    inFlight = Task { continuation.yield(.done(await ops.handle(request))) }
                }
            }
            return true
        }

        for await event in events {
            switch event {
            case .line(.oversized):
                log("dropped a request line over \(maxLineBytes) bytes")
            case .line(.line(let data)):
                if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                    break
                }
                let request = try? decoder.decode(WorkerRequest.self, from: data)
                if queue.count >= maxQueued {
                    let id = request?.id ?? recoverableID(in: data, decoder: decoder)
                    log("queue full: failing request \(id) as busy")
                    if !write(.failure(id, "worker busy")) { inFlight?.cancel(); return }
                } else if let request {
                    queue.append(.handle(request))
                } else {
                    log("malformed request line (\(data.count) bytes)")
                    queue.append(.reply(.failure(recoverableID(in: data, decoder: decoder), "malformed request")))
                }
            case .done(let reply):
                inFlight = nil
                if !write(reply) { inFlight?.cancel(); return }
            case .eof:
                eof = true
                if inFlight != nil || !queue.isEmpty {
                    grace = Task {
                        do { try await Task.sleep(for: eofGrace) } catch { return }
                        continuation.yield(.graceExpired)
                    }
                }
            case .graceExpired:
                if inFlight != nil || !queue.isEmpty { log("stdin closed with work outstanding: abandoning it") }
                inFlight?.cancel()
                return
            }
            if !pump() { inFlight?.cancel(); return }
            if eof, inFlight == nil, queue.isEmpty { return }
        }
    }

    /// The reply encoder. `/` is not escaped: a base64 frame of 0xFF bytes would otherwise double in size and blow the
    /// line cap (`FrameOp.maxRawBytes` assumes one byte per base64 character).
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// The `id` of a line that is JSON but not a valid request, so the daemon can fail that request instead of
    /// waiting for it. 0 when none is recoverable.
    private static func recoverableID(in data: Data, decoder: JSONDecoder) -> Int {
        struct Identified: Decodable { var id: Int }
        return (try? decoder.decode(Identified.self, from: data))?.id ?? 0
    }

    public static let logToStandardError: @Sendable (String) -> Void = { message in
        FileHandle.standardError.write(Data("percolator-sim-worker: \(message)\n".utf8))
    }

    /// Stops the reader thread (at its next wake-up) once the loop is done.
    private final class ReaderControl: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false

        func stop() { lock.lock(); stopped = true; lock.unlock() }

        var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    }

    /// Blocking reads on a plain thread (never the cooperative pool). Ends with `.eof` at EOF or a read error.
    /// The thread reads its own duplicate of `handle`'s descriptor, closed when it ends: it can outlive `run` (stdout
    /// failed while stdin stays open), and the caller may close `handle` meanwhile; reading the bare number would then
    /// read whatever reopened it (#465).
    private static func startReader(
        handle: FileHandle, maxLineBytes: Int, control: ReaderControl,
        log: @escaping @Sendable (String) -> Void, emit: @escaping @Sendable (Event) -> Void
    ) {
        let descriptor = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else {
            log("stdin read failed: errno \(errno)")
            emit(.eof)
            return
        }
        let thread = Thread {
            defer { close(descriptor) }
            var splitter = LineSplitter(maxLineBytes: maxLineBytes)
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            func deliver(_ lines: [LineSplitter.Line]) -> Bool {
                for line in lines {
                    guard !control.isStopped else { return false }
                    emit(.line(line))
                }
                return true
            }
            while !control.isStopped {
                // read(2), not FileHandle.read(upToCount:), which can wait for a full buffer on a pipe.
                let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                if count < 0 { log("stdin read failed: errno \(errno)") }
                guard count > 0 else { break }
                guard deliver(splitter.feed(Data(buffer[0..<count]))) else { return }
            }
            if let last = splitter.finish(), !deliver([last]) { return }
            emit(.eof)
        }
        thread.name = "percolator-sim-worker.stdin"
        thread.start()
    }
}
