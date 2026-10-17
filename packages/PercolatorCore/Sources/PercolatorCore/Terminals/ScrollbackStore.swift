import Foundation
import PercolatorProtocol

/// One terminal's persisted scrollback: `PSB1`, the stream offset just past the last byte (u64, big-endian), then the bytes.
/// Files live in `<project dir>/terminals/<terminal local id>.scrollback`. Writes are atomic (a crash leaves the old file).
struct ScrollbackStore: Sendable {
    private static let magic = Data("PSB1".utf8)
    private static let headerSize = 12

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func url(for id: TerminalID) -> URL {
        directory.appending(path: "\(id.local).scrollback", directoryHint: .notDirectory)
    }

    func write(_ id: TerminalID, endOffset: UInt64, data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var file = Self.magic
        withUnsafeBytes(of: endOffset.bigEndian) { file.append(contentsOf: $0) }
        file.append(data)
        try file.write(to: url(for: id), options: .atomic)
    }

    /// nil when there is no file, or when it is corrupt (wrong magic, truncated header, an offset smaller than the
    /// byte count); a corrupt file is removed so it isn't re-read.
    func read(_ id: TerminalID) -> (endOffset: UInt64, data: Data)? {
        let url = url(for: id)
        guard let file = try? Data(contentsOf: url) else { return nil }
        guard file.count >= Self.headerSize, file.prefix(Self.magic.count) == Self.magic else {
            remove(id)
            return nil
        }
        let endOffset = file[file.startIndex + 4 ..< file.startIndex + Self.headerSize].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let data = Data(file.dropFirst(Self.headerSize))
        guard endOffset >= UInt64(data.count) else {
            remove(id)
            return nil
        }
        return (endOffset, data)
    }

    /// Idempotent.
    func remove(_ id: TerminalID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }
}
