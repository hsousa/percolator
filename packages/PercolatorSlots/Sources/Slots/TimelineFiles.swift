import Darwin
import Foundation
import SlotsClient

/// `<root>/live`: creates timelines and prunes finished ones, each under `live/.lock` (polled, `Timeline.lockWait`). A
/// timeline is built under a `.tmp-` name and renamed into place once its `.lock` is held and `meta.json` written, so
/// no reader or prune ever sees an unlocked one. Only `xcslot` calls these.
public struct TimelineStore: Sendable {
    public let dir: URL

    public init(root: URL) { dir = root.appending(path: Timeline.directory, directoryHint: .isDirectory) }

    public var lockPath: String { dir.appending(path: ".lock").path }
    /// Touched by every prune (its mtime = the last prune).
    var stampPath: String { dir.appending(path: ".pruned").path }

    /// Creates `<pool>-<seq>-<pid>/` (a stale dir of the same name, left by a reset store, is replaced), locks its
    /// `.lock`, writes `meta.json` and opens the JSONL files.
    public func create(
        meta: TimelineMeta, segmentBytes: Int = Timeline.segmentBytes, maxTestEvents: Int = Timeline.maxTestEvents,
        maxSampleBytes: Int = Timeline.maxSampleBytes, lockWait: TimeInterval = Timeline.lockWait
    ) throws -> TimelineWriter {
        try StoreFiles.createDirectory(dir)
        return try FileLock.withLock(at: lockPath, waitingAtMost: lockWait) {
            let name = Timeline.directoryName(pool: meta.pool, seq: meta.seq, pid: meta.pid)
            let target = dir.appending(path: name, directoryHint: .isDirectory)
            let temp = dir.appending(path: "\(StoreFiles.tempPrefix)\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
            if mkdir(temp.path, 0o755) != 0 { throw SlotError.system("mkdir \(temp.path)", errno) }
            let lock = try FileLock.open(temp.appending(path: Timeline.lockFile).path, flags: O_RDWR | O_CREAT)
            var writer = TimelineWriter(dir: target, lockFd: lock, segmentBytes: segmentBytes, maxTestEvents: maxTestEvents, maxSampleBytes: maxSampleBytes)
            do {
                guard try FileLock.tryLock(lock) else { throw SlotError.system("flock \(temp.path)", EWOULDBLOCK) }
                try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(meta), to: temp.appending(path: Timeline.metaFile))
                if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
                if Darwin.rename(temp.path, target.path) != 0 { throw SlotError.system("rename \(target.path)", errno) }
                try writer.openFiles()
                return writer
            } catch {
                writer.close()
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
        }
    }

    /// Says on `record`'s timeline, a run that failed, that its failed tests run again, until `RerunMark.end` or the end of this
    /// process. Nil without a timeline (off, pruned).
    public func beginRerun(of record: RunRecord) throws -> RerunMark? {
        let name = Timeline.directoryName(pool: record.pool, seq: record.seq, pid: record.pid)
        let target = dir.appending(path: name, directoryHint: .isDirectory)
        var info = stat()
        guard lstat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let lock = try FileLock.open(target.appending(path: Timeline.rerunLockFile).path, flags: O_RDWR | O_CREAT | O_NOFOLLOW)
        guard (try? FileLock.tryLock(lock)) == true else {
            FileLock.close(lock)
            return nil
        }
        return RerunMark(dir: target, lock: lock)
    }

    /// Deletes finished timelines (exit event, or no live holder) that ended more than `maxAge` before `now` or fall
    /// outside the newest `keep`. Live ones and names that aren't `<pool>-<seq>-<pid>` are never touched. Throws when
    /// `live/.lock` stays held for `lockWait`.
    public func prune(
        now: Date, maxAge: TimeInterval = Timeline.maxAge, keep: Int = Timeline.keepFinished, lockWait: TimeInterval = Timeline.lockWait
    ) throws {
        try StoreFiles.createDirectory(dir)
        try FileLock.withLock(at: lockPath, waitingAtMost: lockWait) {
            var finished: [(name: String, endedAt: Date)] = []
            for name in try StoreFiles.list(dir) {
                let url = dir.appending(path: name, directoryHint: .isDirectory)
                // A crashed create's temp dir: nothing holds its lock (creates run under this lock, so none is midway).
                if name.hasPrefix(StoreFiles.tempPrefix) {
                    var info = stat()
                    if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, !TimelineReader(dir: url).holderAlive() {
                        try? FileManager.default.removeItem(at: url)
                    }
                    continue
                }
                guard Timeline.parseDirectoryName(name) != nil else { continue }
                let reader = TimelineReader(dir: url)
                if reader.holderAlive() { continue }
                finished.append((name, reader.endedAt() ?? reader.lastWrite() ?? .distantPast))
            }
            for name in Self.toPrune(finished, now: now, maxAge: maxAge, keep: keep) {
                try? FileManager.default.removeItem(at: dir.appending(path: name, directoryHint: .isDirectory))
            }
            _ = Darwin.close(Darwin.open(stampPath, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644))
            _ = utimes(stampPath, nil)
        }
    }

    /// `prune` when `shouldPrune` says so: the check is a directory listing and a stat, no lock.
    public func pruneIfDue(now: Date, keep: Int = Timeline.keepFinished) throws {
        let entries = ((try? StoreFiles.list(dir)) ?? []).count { Timeline.parseDirectoryName($0) != nil }
        guard Self.shouldPrune(entries: entries, lastPrune: SlotStore.modificationDate(stampPath), now: now, keep: keep) else { return }
        try prune(now: now, keep: keep)
    }

    public static let pruneInterval: TimeInterval = 3600

    /// Over `keep` timelines, never pruned, or not for `pruneInterval`: pruning reads every timeline, so most starts skip it.
    static func shouldPrune(entries: Int, lastPrune: Date?, now: Date, keep: Int) -> Bool {
        guard entries <= keep, let lastPrune else { return true }
        return now.timeIntervalSince(lastPrune) > pruneInterval
    }

    /// Names past `maxAge` or beyond the newest `keep` (by `endedAt`).
    static func toPrune(_ finished: [(name: String, endedAt: Date)], now: Date, maxAge: TimeInterval, keep: Int) -> [String] {
        let sorted = finished.sorted { $0.endedAt > $1.endedAt }
        return sorted.enumerated().compactMap { index, entry in
            index >= keep || now.timeIntervalSince(entry.endedAt) > maxAge ? entry.name : nil
        }
    }
}

/// A second run that waits, runs or is being judged (#1615): its lock goes with the shim, however that ends.
public struct RerunMark: Sendable, Equatable {
    let dir: URL
    let lock: Int32

    /// Call once.
    public func end(_ verdict: RerunVerdict) {
        // Before the lock goes: who finds it free reads the verdict.
        if let data = try? StoreCoding.encoder().encode(verdict) {
            try? StoreFiles.writeAtomically(data, to: dir.appending(path: Timeline.rerunFile))
        }
        FileLock.unlockAndClose(lock)
    }
}

/// The run's writer: holds the dir's `.lock` until `close()` (a reader seeing it free knows the run ended). Not
/// thread-safe (the CLI serialises it). Test events past `maxTestEvents` and samples past `maxSampleBytes` are dropped.
public struct TimelineWriter: Sendable {
    public let dir: URL
    /// Internal so tests can stand in for a spawning child's copy (`dup`); -1 once closed.
    private(set) var lockFd: Int32
    private var eventsFd: Int32 = -1
    private var samplesFd: Int32 = -1
    private var segmentFd: Int32 = -1
    private var segmentIndex = -1
    private var segments: OutputSegments
    private let maxTestEvents: Int
    private let maxSampleBytes: Int
    private var testEvents = 0
    private var sampleBytes = 0

    init(dir: URL, lockFd: Int32, segmentBytes: Int, maxTestEvents: Int, maxSampleBytes: Int) {
        self.dir = dir
        self.lockFd = lockFd
        segments = OutputSegments(limit: segmentBytes)
        self.maxTestEvents = maxTestEvents
        self.maxSampleBytes = maxSampleBytes
    }

    mutating func openFiles() throws {
        eventsFd = try FileLock.open(dir.appending(path: Timeline.eventsFile).path, flags: O_WRONLY | O_CREAT | O_APPEND)
        samplesFd = try FileLock.open(dir.appending(path: Timeline.samplesFile).path, flags: O_WRONLY | O_CREAT | O_APPEND)
    }

    public mutating func append(events: [TimelineEvent]) throws {
        guard eventsFd >= 0, !events.isEmpty else { return }
        let encoder = StoreCoding.encoder()
        var data = Data()
        for event in events {
            if event.kind == .test {
                testEvents += 1
                if testEvents > maxTestEvents {
                    if testEvents == maxTestEvents + 1 { data += try encoder.encode(TimelineEvent(at: event.at, kind: .truncated)) + Data("\n".utf8) }
                    continue
                }
            }
            data += try encoder.encode(event) + Data("\n".utf8)
        }
        try FileLock.writeAll(eventsFd, data)
    }

    public mutating func append(samples: [TimelineSample]) throws {
        guard samplesFd >= 0, !samples.isEmpty else { return }
        let encoder = StoreCoding.encoder()
        var data = Data()
        for sample in samples {
            let line = try encoder.encode(sample) + Data("\n".utf8)
            guard sampleBytes + data.count + line.count <= maxSampleBytes else { break }
            data += line
        }
        sampleBytes += data.count
        if !data.isEmpty { try FileLock.writeAll(samplesFd, data) }
    }

    public mutating func append(lines: [String]) throws {
        guard lockFd >= 0, !lines.isEmpty else { return }
        for action in segments.place(lines) {
            switch action {
            case .append(let index, let data):
                if index != segmentIndex {
                    if segmentFd >= 0 { FileLock.close(segmentFd) }
                    segmentFd = -1
                    segmentFd = try FileLock.open(dir.appending(path: OutputSegments.fileName(index)).path, flags: O_WRONLY | O_CREAT | O_APPEND)
                    segmentIndex = index
                }
                try FileLock.writeAll(segmentFd, data)
            case .delete(let index):
                _ = Darwin.unlink(dir.appending(path: OutputSegments.fileName(index)).path)
            }
        }
    }

    /// Closes every file and drops the lock (the timeline reads as ended). Idempotent.
    public mutating func close() {
        for fd in [segmentFd, samplesFd, eventsFd] where fd >= 0 { FileLock.close(fd) }
        if lockFd >= 0 { FileLock.unlockAndClose(lockFd) }
        segmentFd = -1
        samplesFd = -1
        eventsFd = -1
        lockFd = -1
    }
}

/// Reads a timeline dir; never writes or creates anything (`holderAlive` takes a dead holder's `.lock` for an instant).
/// Every read is size-capped; undecodable or oversized records are skipped, a torn last line is left for the next read.
/// Only regular files are read: a symlink is not followed and a FIFO or device never opened blocking (the daemon reads
/// on a serial queue), both read as absent.
public struct TimelineReader: Sendable {
    /// A JSONL record longer than this is skipped.
    public static let maxRecordBytes = 64 * 1024
    /// At most this much is read per call (callers continue from `next`).
    public static let readLimit = 4 * 1024 * 1024

    public struct Chunk<Item: Sendable>: Sendable {
        public var items: [Item]
        /// Offset after the last complete line read (a torn last line is left for the next read).
        public var next: UInt64
    }

    public struct OutputPosition: Sendable, Equatable {
        public var segment: Int
        public var offset: UInt64

        public init(segment: Int, offset: UInt64) {
            self.segment = segment
            self.offset = offset
        }
    }

    public let dir: URL

    public init(dir: URL) { self.dir = dir }

    public func meta() -> TimelineMeta? { document(Timeline.metaFile) }

    /// What the second run of its failed tests does or did; nil: none, or it didn't prove them.
    public func rerun() -> SlotsTimelines.Rerun? {
        if isHeld(Timeline.rerunLockFile) { return .running }
        let verdict: RerunVerdict? = document(Timeline.rerunFile)
        return verdict?.passed == true ? .passed : nil
    }

    private func document<T: Decodable>(_ name: String) -> T? {
        guard let fd = Self.openRegular(dir.appending(path: name)) else { return nil }
        defer { FileLock.close(fd) }
        return StoreFiles.read(fd: fd, limit: Self.maxRecordBytes).flatMap { try? StoreCoding.decoder().decode(T.self, from: $0) }
    }

    public func events(from offset: UInt64 = 0) -> Chunk<TimelineEvent> { jsonl(Timeline.eventsFile, from: offset) }

    public func samples(from offset: UInt64 = 0) -> Chunk<TimelineSample> { jsonl(Timeline.samplesFile, from: offset) }

    /// The last `lines` complete output lines (newest segment first, then older ones) and the position after them.
    public func outputTail(lines count: Int) -> (lines: [String], position: OutputPosition) {
        let indexes = segmentIndexes()
        guard let newest = indexes.last else { return ([], OutputPosition(segment: 0, offset: 0)) }
        var collected: [String] = []
        var position = OutputPosition(segment: newest, offset: 0)
        for index in indexes.reversed() {
            let (lines, end) = segmentLines(index, from: 0)
            if index == newest { position.offset = end }
            collected = lines + collected
            if collected.count >= count { break }
        }
        return (Array(collected.suffix(max(0, count))), position)
    }

    /// Complete lines written after `position`. `skipped`: the segment it pointed into is gone (lines were lost).
    public func output(after position: OutputPosition) -> (lines: [String], position: OutputPosition, skipped: Bool) {
        let indexes = segmentIndexes().filter { $0 >= position.segment }
        guard let first = indexes.first else { return ([], position, false) }
        let skipped = first > position.segment
        var lines: [String] = []
        var next = position
        for index in indexes {
            let (read, end) = segmentLines(index, from: index == position.segment ? position.offset : 0)
            lines += read
            next = OutputPosition(segment: index, offset: end)
        }
        return (lines, next, skipped)
    }

    /// Whether a writer holds the dir's `.lock` (no `.lock` = not alive; any other open or lock error counts as alive:
    /// never prune what can't be checked).
    public func holderAlive() -> Bool { isHeld(Timeline.lockFile) }

    private func isHeld(_ name: String) -> Bool {
        let fd: Int32
        do {
            fd = try FileLock.open(dir.appending(path: name).path, flags: O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        } catch SlotError.system(_, ENOENT) {
            return false
        } catch {
            return true
        }
        // Unlocked, not just closed: a probe's lock on a dead holder's file would read as alive to the next one.
        defer { FileLock.unlockAndClose(fd) }
        guard Self.isRegular(fd) else { return true }
        return (try? !FileLock.tryLock(fd)) ?? true
    }

    /// The `exit` event's time, from the last `maxRecordBytes` of `events.jsonl` (it is the last event written).
    public func endedAt() -> Date? {
        tailEvents().last { $0.kind == .exit }?.at
    }

    /// The last event that ends the ticket (`Timeline.endingKinds`), from the last `maxRecordBytes` of `events.jsonl`.
    public func ending() -> TimelineEvent? {
        tailEvents().last { Timeline.endingKinds.contains($0.kind) }
    }

    private func tailEvents() -> [TimelineEvent] {
        guard let fd = Self.openRegular(dir.appending(path: Timeline.eventsFile)) else { return [] }
        defer { FileLock.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return [] }
        let start = max(0, Int64(info.st_size) - Int64(Self.maxRecordBytes))
        let chunk: Chunk<TimelineEvent> = Self.decodeLines(Self.read(fd, from: UInt64(start), limit: Self.maxRecordBytes), base: UInt64(start))
        return chunk.items
    }

    /// Newest mtime among the dir's files except `.lock` (a crashed holder's end), nil when there are none.
    public func lastWrite() -> Date? {
        let names = (try? StoreFiles.list(dir)) ?? []
        return names.filter { $0 != Timeline.lockFile }.compactMap { SlotStore.modificationDate(dir.appending(path: $0).path) }.max()
    }

    // MARK: - Files

    private func segmentIndexes() -> [Int] {
        ((try? StoreFiles.list(dir)) ?? []).compactMap(OutputSegments.parseIndex).sorted()
    }

    private func segmentLines(_ index: Int, from offset: UInt64) -> (lines: [String], end: UInt64) {
        guard let fd = Self.openRegular(dir.appending(path: OutputSegments.fileName(index))) else { return ([], offset) }
        defer { FileLock.close(fd) }
        let data = Self.read(fd, from: offset, limit: Self.readLimit)
        guard let last = data.lastIndex(of: 0x0A) else { return ([], offset) }
        let complete = data[data.startIndex..<last]
        let lines = complete.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return (lines, offset + UInt64(last - data.startIndex + 1))
    }

    private func jsonl<Item: Decodable & Sendable>(_ name: String, from offset: UInt64) -> Chunk<Item> {
        guard let fd = Self.openRegular(dir.appending(path: name)) else { return Chunk(items: [], next: offset) }
        defer { FileLock.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return Chunk(items: [], next: offset) }
        // A file shorter than the offset was replaced: start over.
        let start = UInt64(info.st_size) < offset ? 0 : offset
        return Self.decodeLines(Self.read(fd, from: start, limit: Self.readLimit), base: start)
    }

    /// Complete lines of `data` (read at `base`) decoded as `Item`; bad or oversized lines skipped. A trailing partial
    /// line is left unread, unless it is already oversized (skipped whole, or it would block the file forever).
    static func decodeLines<Item: Decodable & Sendable>(_ data: Data, base: UInt64) -> Chunk<Item> {
        let decoder = StoreCoding.decoder()
        var items: [Item] = []
        var consumed = 0
        var start = data.startIndex
        while start < data.endIndex {
            guard let newline = data[start...].firstIndex(of: 0x0A) else {
                if data.endIndex - start > maxRecordBytes { consumed = data.endIndex - data.startIndex }
                break
            }
            let line = data[start..<newline]
            if !line.isEmpty, line.count <= maxRecordBytes, let item = try? decoder.decode(Item.self, from: line) { items.append(item) }
            start = newline + 1
            consumed = start - data.startIndex
        }
        return Chunk(items: items, next: base + UInt64(consumed))
    }

    /// `url` opened read-only if it is a regular file (not a symlink, FIFO, device or dir), else nil.
    static func openRegular(_ url: URL) -> Int32? {
        guard let fd = try? FileLock.open(url.path, flags: O_RDONLY | O_NONBLOCK | O_NOFOLLOW) else { return nil }
        guard isRegular(fd) else {
            FileLock.close(fd)
            return nil
        }
        return fd
    }

    static func isRegular(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func read(_ fd: Int32, from offset: UInt64, limit: Int) -> Data {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var data = Data()
        var position = off_t(offset)
        while data.count < limit {
            let want = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, position) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
            position += off_t(count)
        }
        return data
    }
}
