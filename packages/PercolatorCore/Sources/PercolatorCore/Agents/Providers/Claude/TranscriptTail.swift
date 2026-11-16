import Foundation
import PercolatorProtocol

/// Claude's `HistoryMirror`: follows an agent's transcript while its TUI appends to it, and publishes what each new
/// complete line decodes to (with `makeDecoder`, a fresh one per file). Polls (a few times a second) instead of watching:
/// the file is one Claude owns, and a poll is trivially testable.
actor TranscriptTail: HistoryMirror {
    /// Its executor (#761): every poll stats and reads the transcript, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.transcript-tail"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let locate: @Sendable () -> URL?
    private let interval: Duration
    private let publish: @Sendable (AgentEvent) -> Void
    private let makeDecoder: @Sendable () -> ClaudeTranscriptDecoder
    private var decoder: ClaudeTranscriptDecoder
    private var url: URL?
    /// Where the next read starts; nil until the file is known (a file found later is read from its start).
    private var offset: UInt64?
    /// The trailing bytes of the last read that don't end in a newline yet.
    private var carry = Data()
    private var task: Task<Void, Never>?
    /// The file was there at `start()` but its size couldn't be read: skip to its end on the first read that can, rather
    /// than publish again what the conversation was seeded with.
    private var skipToEnd = false
    /// Set once `stop()` has done its last read: nothing is published after it returns, and the tail can't start again.
    private var stopped = false
    /// `start()` has run: a `stop()` before it has nothing to read (and must not read the whole file from 0).
    private var started = false

    init(
        locate: @escaping @Sendable () -> URL?, makeDecoder: @escaping @Sendable () -> ClaudeTranscriptDecoder = { ClaudeTranscriptDecoder() }, interval: Duration = .milliseconds(300),
        publish: @escaping @Sendable (AgentEvent) -> Void
    ) {
        self.locate = locate
        self.makeDecoder = makeDecoder
        decoder = makeDecoder()
        self.interval = interval
        self.publish = publish
    }

    /// Starts following from the end of the file as it is now: what is already there is in the conversation already.
    func start() {
        guard task == nil, !stopped else { return }
        started = true
        if let found = locate() {
            url = found
            offset = Self.size(of: found)
            skipToEnd = offset == nil
        }
        let interval = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.poll()
            }
        }
    }

    /// Stops, after one last read so lines written just before aren't lost. Nothing is published once it returns.
    func stop() {
        guard !stopped else { return }
        guard started else {
            stopped = true
            return
        }
        task?.cancel()
        task = nil
        poll()
        stopped = true
    }

    private static func size(of url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil
    }

    private func poll() {
        guard !stopped, let found = locate() else { return }
        if found != url {
            url = found
            offset = nil
            carry = Data()
            decoder = makeDecoder()
            skipToEnd = false
        }
        guard let handle = try? FileHandle(forReadingFrom: found) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        if skipToEnd {
            skipToEnd = false
            offset = size
            return
        }
        var start = offset ?? 0
        if size < start {
            // Rewritten under us: read it all again.
            start = 0
            carry = Data()
            decoder = makeDecoder()
        }
        guard size > start else {
            offset = size
            return
        }
        guard (try? handle.seek(toOffset: start)) != nil else { return }
        // At most `size - start` bytes, in chunks, so a long transcript (or a re-read after a rewrite) never sits in memory whole.
        // A failed read leaves `offset` at the last chunk published, so the next poll retries the rest.
        var position = start
        while position < size {
            let wanted = Int(min(UInt64(Self.chunkSize), size - position))
            guard let data = try? handle.read(upToCount: wanted), !data.isEmpty else { return }
            position += UInt64(data.count)
            offset = position
            publishLines(in: data)
        }
    }

    /// Reads at most this many bytes at a time.
    static let chunkSize = 1024 * 1024

    /// Publishes the complete lines of `carry + data` and keeps the unterminated rest (bytes, so a character split across
    /// two reads is whole again once the line is).
    private func publishLines(in data: Data) {
        let buffer = carry + data
        guard let lastNewline = buffer.lastIndex(of: 0x0A) else {
            carry = buffer
            return
        }
        carry = Data(buffer[buffer.index(after: lastNewline)...])
        for line in buffer[..<lastNewline].split(separator: 0x0A) {
            for event in decoder.decode(line: Data(line)).events { publish(event) }
        }
    }
}
