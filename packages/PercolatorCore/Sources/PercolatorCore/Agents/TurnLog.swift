import Foundation
import PercolatorProtocol
import Synchronization
import os

/// One agent's persisted turn results (`TurnResult`s are not part of Claude's transcript, so a rebuilt conversation
/// would lose them). Files live in `<project dir>/turns/<agent local id>.jsonl`: one JSON object per line,
/// `{"at": <ISO8601 UTC, fractional seconds>, "result": <TurnResult>, "cacheTTL": <seconds>?}`, or for an idle compaction
/// (#449) `{"at", "idleCompaction": {"notice", "prompt"}}` (no `result`: an older daemon skips the line); append-only,
/// newest `maxEntries` lines kept.
struct TurnLog: Sendable {
    struct Entry: Sendable, Equatable {
        var at: Date
        var result: TurnResult
        /// The prompt cache TTL (seconds) the turn's requests wrote with (`ProviderOutput.cacheTTL`); nil when unknown.
        var cacheTTL: Int?
    }

    /// The daemon's idle compaction of the conversation (#449): what its rebuilt history shows in place of the provider's
    /// plain compaction notice with the same id, and the prompt row it hides.
    struct IdleCompaction: Codable, Sendable, Equatable {
        var notice: AgentNotice
        /// What the turn sent (Claude: `/compact`), shown by a rebuilt history as a prompt row right after the notice.
        var prompt: String
    }

    struct IdleCompactionEntry: Sendable, Equatable {
        var at: Date
        var compaction: IdleCompaction
    }

    static let maxEntries = 500
    /// The file is rewritten only once it holds more valid lines than this (not on every append at the cap).
    static let trimThreshold = 600
    /// Reads (and trims) look at no more than the last this many bytes of a file.
    static let maxReadBytes = 8 * 1024 * 1024

    private struct Record: Codable {
        var at: String
        var result: TurnResult?
        var cacheTTL: Int?
        var idleCompaction: IdleCompaction?
    }

    private enum Line {
        case turn(Entry)
        case idleCompaction(IdleCompactionEntry)
    }

    let directory: URL

    /// nil for a local id that isn't a plain file name (see `PercolatorPaths.isSafeFileName`); such ids never reach the disk.
    func url(for id: AgentID) -> URL? {
        let local = id.local
        guard PercolatorPaths.isSafeFileName(local) else { return nil }
        return directory.appending(path: "\(local).jsonl", directoryHint: .notDirectory)
    }

    /// A no-op for an id that has no file name. Appends and trims are serialized process-wide (`lock`); the line goes out as
    /// one `write` on an O_APPEND descriptor. A failed trim is logged and never fails the append.
    func append(_ result: TurnResult, at: Date, cacheTTL: Int? = nil, for id: AgentID) throws {
        try append(Record(at: Self.stamp(at), result: result, cacheTTL: cacheTTL), for: id)
    }

    func append(_ entry: Entry, for id: AgentID) throws {
        try append(entry.result, at: entry.at, cacheTTL: entry.cacheTTL, for: id)
    }

    /// Records an idle compaction (#449) at `at`.
    func append(_ compaction: IdleCompaction, at: Date, for id: AgentID) throws {
        try append(Record(at: Self.stamp(at), idleCompaction: compaction), for: id)
    }

    /// The style truncates to milliseconds, and a double like x.123 can sit just below it (printing .122): format the middle of the nearest millisecond.
    private static func stamp(_ at: Date) -> String {
        let milliseconds = (at.timeIntervalSince1970 * 1000).rounded()
        return Date(timeIntervalSince1970: (milliseconds + 0.5) / 1000).formatted(format)
    }

    private func append(_ record: Record, for id: AgentID) throws {
        guard let url = url(for: id) else { return }
        var line = try PercolatorJSON.encoder().encode(record)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.lock.withLock { _ in
            // A crash mid-write leaves a line without its newline: end it so this record isn't glued to it.
            if Self.endsWithPartialLine(url) { line.insert(0x0A, at: line.startIndex) }
            try Self.appendAtomically(line, to: url)
            do {
                try trimIfNeeded(url)
            } catch {
                Self.logger.error("turn log trim failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Oldest first, at most the newest `maxEntries`; lines that don't decode are skipped. Lock-free: trims replace the file atomically.
    func read(_ id: AgentID) -> [Entry] {
        readLines(id).compactMap { if case let .turn(entry) = $0 { entry } else { nil } }
    }

    /// The agent's recorded idle compactions (#449), oldest first, from the same newest `maxEntries` lines as `read`.
    func readIdleCompactions(_ id: AgentID) -> [IdleCompactionEntry] {
        readLines(id).compactMap { if case let .idleCompaction(entry) = $0 { entry } else { nil } }
    }

    /// The newest line when it is a turn; nil when it is an idle compaction (nothing happened since) or there is none.
    func lastTurn(_ id: AgentID) -> Entry? {
        if case let .turn(entry) = readLines(id).last { entry } else { nil }
    }

    private func readLines(_ id: AgentID) -> [Line] {
        guard let url = url(for: id), let data = Self.readTail(url) else { return [] }
        return Array(Self.decode(data).suffix(Self.maxEntries).map(\.entry))
    }

    /// Idempotent. Under `lock`, so a trim in flight can't bring the removed log back.
    func remove(_ id: AgentID) {
        guard let url = url(for: id) else { return }
        Self.lock.withLock { _ in
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")
    /// Process-wide: serializes appends against trims so a trim's rewrite can't drop a concurrent append.
    private static let lock = Mutex<Void>(())
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// A line with a `result` is a turn (an `idleCompaction` beside it is ignored); one without is an idle compaction, or
    /// nothing (skipped) when it has neither.
    private static func decode(_ data: Data) -> [(line: Data, entry: Line)] {
        let decoder = PercolatorJSON.decoder()
        return data.split(separator: 0x0A).compactMap { slice in
            let line = Data(slice)
            guard let record = try? decoder.decode(Record.self, from: line),
                  let at = try? format.parse(record.at) else { return nil }
            if let result = record.result {
                // A TTL no request writes with is a hand-edited or hostile line: unknown.
                let ttl = record.cacheTTL.flatMap { $0 > 0 ? $0 : nil }
                return (line, .turn(Entry(at: at, result: result, cacheTTL: ttl)))
            }
            guard let compaction = record.idleCompaction else { return nil }
            return (line, .idleCompaction(IdleCompactionEntry(at: at, compaction: compaction)))
        }
    }

    /// Rewrites the file with the newest `maxEntries` valid lines once it holds more than `trimThreshold` (atomic: a crash leaves the old file). Call under `lock`.
    /// Decodes only once the file has more newlines than `trimThreshold` (valid lines ≤ newlines): decoding on every
    /// append made filling a log quadratic (#610).
    private func trimIfNeeded(_ url: URL) throws {
        guard let data = Self.readTail(url), Self.newlineCount(data) > Self.trimThreshold else { return }
        let lines = Self.decode(data).map(\.line)
        guard lines.count > Self.trimThreshold else { return }
        var kept = Data()
        for line in lines.suffix(Self.maxEntries) {
            kept.append(line)
            kept.append(0x0A)
        }
        try kept.write(to: url, options: .atomic)
    }

    /// `memchr` per line, not a Swift loop per byte (runs on every append, debug and coverage builds included).
    static func newlineCount(_ data: Data) -> Int {
        data.withUnsafeBytes { bytes in
            guard var cursor = bytes.baseAddress else { return 0 }
            let end = cursor + bytes.count
            var count = 0
            while cursor < end, let hit = memchr(cursor, 0x0A, end - cursor) {
                count += 1
                cursor = UnsafeRawPointer(hit) + 1
            }
            return count
        }
    }

    /// The whole file, or its last `maxReadBytes` without the (possibly cut) first line. nil when it can't be read.
    private static func readTail(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let cut = size > UInt64(maxReadBytes)
        guard (try? handle.seek(toOffset: cut ? size - UInt64(maxReadBytes) : 0)) != nil,
              var data = try? handle.readToEnd() else { return cut ? nil : Data() }
        if cut {
            if let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(data.startIndex ... newline) } else { data.removeAll() }
        }
        return data
    }

    /// True when the file is non-empty and its last byte isn't a newline. A separate read-only open keeps the write one O_APPEND write.
    private static func endsWithPartialLine(_ url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > 0 else { return false }
        var byte: UInt8 = 0
        guard pread(descriptor, &byte, 1, info.st_size - 1) == 1 else { return false }
        return byte != 0x0A
    }

    private static func appendAtomically(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var written = 0
        try data.withUnsafeBytes { buffer in
            while written < buffer.count {
                let count = write(descriptor, buffer.baseAddress! + written, buffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                written += count
            }
        }
    }
}
