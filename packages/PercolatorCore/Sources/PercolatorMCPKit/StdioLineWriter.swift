import Foundation

/// percolator-mcp's stdio: lines in from stdin, lines out to stdout, one whole line per write (answers to concurrent
/// requests never interleave).
public actor StdioLineWriter {
    private let handle: FileHandle
    private var failed = false

    public init(handle: FileHandle) {
        self.handle = handle
    }

    /// Writes `line` and a newline. Once a write fails (the client hung up) the rest are dropped.
    public func write(_ line: Data) {
        guard !failed else { return }
        do {
            try handle.write(contentsOf: line + Data([0x0A]))
        } catch {
            failed = true
        }
    }

    /// The lines read from `handle` (split by `LineSplitter`), ending at EOF or a read error. An oversized line is
    /// passed on as a single 0xFF byte, which the server answers with a parse error.
    public static func lines(from handle: FileHandle, maxLineBytes: Int = 8 << 20) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let reader = Task.detached {
                var splitter = LineSplitter(maxLineBytes: maxLineBytes)
                func yield(_ line: LineSplitter.Line) {
                    switch line {
                    case .line(let data): continuation.yield(data)
                    case .oversized: continuation.yield(Data([0xFF]))
                    }
                }
                do {
                    for try await byte in handle.bytes {
                        if let line = splitter.feed(byte) { yield(line) }
                    }
                } catch {}
                if let last = splitter.finish() { yield(last) }
                continuation.finish()
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}
