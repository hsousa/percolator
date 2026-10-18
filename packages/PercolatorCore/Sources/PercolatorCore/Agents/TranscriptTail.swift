import Foundation
import PercolatorProtocol

/// Follows a Claude transcript while Claude's TUI appends to it, and publishes what each new complete line decodes to.
/// Polls (a few times a second) instead of watching: the file is one Claude owns, and a poll is trivially testable.
actor TranscriptTail {
    private let locate: @Sendable () -> URL?
    private let interval: Duration
    private let publish: @Sendable (AgentEvent) -> Void
    private var adapter = ClaudeAdapter(mode: .transcript)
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

    init(locate: @escaping @Sendable () -> URL?, interval: Duration = .milliseconds(300), publish: @escaping @Sendable (AgentEvent) -> Void) {
        self.locate = locate
        self.interval = interval
        self.publish = publish
    }

    /// Starts following from the end of the file as it is now: what is already there is in the conversation already.
    func start() {
        guard task == nil, !stopped else { return }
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
            adapter = ClaudeAdapter(mode: .transcript)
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
            adapter = ClaudeAdapter(mode: .transcript)
        }
        guard size > start else {
            offset = size
            return
        }
        // A failed read leaves `offset` where it was, so the next poll retries those bytes.
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd(), !data.isEmpty else { return }
        offset = start + UInt64(data.count)
        let buffer = carry + data
        guard let lastNewline = buffer.lastIndex(of: 0x0A) else {
            carry = buffer
            return
        }
        carry = Data(buffer[buffer.index(after: lastNewline)...])
        for line in buffer[..<lastNewline].split(separator: 0x0A) {
            for case let .event(event) in adapter.decode(Data(line)) { publish(event) }
        }
    }
}
