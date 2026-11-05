import Foundation

/// Splits a byte stream on `\n`. A line longer than `maxLineBytes` is reported once as `.oversized` and the rest of
/// it (up to its newline) is discarded, so one bad line never grows memory or desynchronises the following ones.
struct LineSplitter {
    enum Line: Equatable {
        case line(Data)
        case oversized
    }

    let maxLineBytes: Int
    private var buffer = Data()
    private var discarding = false

    init(maxLineBytes: Int) {
        self.maxLineBytes = maxLineBytes
    }

    mutating func feed(_ chunk: Data) -> [Line] {
        var lines: [Line] = []
        var rest = chunk[...]
        while !rest.isEmpty {
            if let newline = rest.firstIndex(of: 0x0A) {
                let head = rest[rest.startIndex..<newline]
                rest = rest[rest.index(after: newline)...]
                if discarding {
                    discarding = false
                } else if buffer.count + head.count > maxLineBytes {
                    lines.append(.oversized)
                } else {
                    var line = buffer
                    line.append(contentsOf: head)
                    lines.append(.line(trimmed(line)))
                }
                buffer.removeAll(keepingCapacity: true)
            } else {
                if !discarding {
                    if buffer.count + rest.count > maxLineBytes {
                        lines.append(.oversized)
                        discarding = true
                        buffer.removeAll(keepingCapacity: false)
                    } else {
                        buffer.append(contentsOf: rest)
                    }
                }
                rest = rest[rest.endIndex...]
            }
        }
        return lines
    }

    /// The unterminated tail at EOF, if any.
    mutating func finish() -> Line? {
        defer { buffer.removeAll(); discarding = false }
        guard !discarding, !buffer.isEmpty else { return nil }
        return .line(trimmed(buffer))
    }

    private func trimmed(_ data: Data) -> Data {
        data.last == 0x0D ? data.dropLast() : data
    }
}
