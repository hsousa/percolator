import Foundation
import PercolatorProtocol

/// One terminal's persisted scrollback: `PSB1`, the stream offset just past the last byte (u64, big-endian), then the bytes.
/// Files live in `<project dir>/terminals/<terminal local id>.scrollback`. Writes are atomic (a crash leaves the old file).
struct ScrollbackStore: Sendable {
    private static let magic = Data("PSB1".utf8)
    private static let headerSize = 12
    /// A sane cap on a stored offset: far beyond any real stream (2^62 bytes), far enough from UInt64.max that appends can't overflow.
    static let maxEndOffset = UInt64.max / 4

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// nil for a local id that isn't a plain file name (sessions.json is hand-editable): empty, starting with `.`, longer
    /// than 128 bytes, or anything outside `[A-Za-z0-9._-]`. Such ids never reach the disk.
    func url(for id: TerminalID) -> URL? {
        let local = id.local
        guard PercolatorPaths.isSafeFileName(local) else { return nil }
        return directory.appending(path: "\(local).scrollback", directoryHint: .notDirectory)
    }

    /// A no-op for an id that has no file name (see `url(for:)`).
    func write(_ id: TerminalID, endOffset: UInt64, data: Data) throws {
        guard let url = url(for: id) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var file = Self.magic
        withUnsafeBytes(of: endOffset.bigEndian) { file.append(contentsOf: $0) }
        file.append(data)
        try file.write(to: url, options: .atomic)
    }

    /// nil when there is no file, or when it is corrupt (wrong magic, truncated header, an offset smaller than the
    /// byte count or beyond `maxEndOffset`); a corrupt file is removed so it isn't re-read.
    func read(_ id: TerminalID) -> (endOffset: UInt64, data: Data)? {
        guard let url = url(for: id), let file = try? Data(contentsOf: url) else { return nil }
        guard file.count >= Self.headerSize, file.prefix(Self.magic.count) == Self.magic else {
            remove(id)
            return nil
        }
        let endOffset = file[file.startIndex + 4 ..< file.startIndex + Self.headerSize].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let data = Data(file.dropFirst(Self.headerSize))
        // A hand-edited offset near UInt64.max would overflow `ByteRing.append` once the restored terminal prints.
        guard endOffset >= UInt64(data.count), endOffset <= Self.maxEndOffset else {
            remove(id)
            return nil
        }
        return (endOffset, data)
    }

    /// Idempotent.
    func remove(_ id: TerminalID) {
        guard let url = url(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
