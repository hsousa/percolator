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

    init(locate: @escaping @Sendable () -> URL?, interval: Duration = .milliseconds(300), publish: @escaping @Sendable (AgentEvent) -> Void) {
        self.locate = locate
        self.interval = interval
        self.publish = publish
    }

    /// Starts following from the end of the file as it is now: what is already there is in the conversation already.
    func start() {
        guard task == nil else { return }
        if let found = locate() {
            url = found
            offset = Self.size(of: found)
        }
        let interval = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.poll()
            }
        }
    }

    /// Stops, after one last read so lines written just before aren't lost.
    func stop() {
        task?.cancel()
        task = nil
        poll()
    }

    private static func size(of url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil
    }

    private func poll() {
        guard let found = locate() else { return }
        if found != url {
            url = found
            offset = nil
            carry = Data()
            adapter = ClaudeAdapter(mode: .transcript)
        }
        guard let handle = try? FileHandle(forReadingFrom: found) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        var start = offset ?? 0
        if size < start {
            // Rewritten under us: read it all again.
            start = 0
            carry = Data()
            adapter = ClaudeAdapter(mode: .transcript)
        }
        guard size > start, (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd(), !data.isEmpty else {
            offset = size
            return
        }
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
