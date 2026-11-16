import Darwin
import Foundation

/// A job's xcslot timeline (#707, ADR 0013) written by hand the way `xcslot` would (`live/<pool>-<seq>-<pid>/`: format in
/// the Slots package's `Timeline.swift`; the UI test target can't import it). While `SlotTimelineWriter` is open it
/// holds the dir's `.lock` (the run is live); `finish` writes the exit event, then lets go.
final class SlotTimelineWriter {
    let dir: URL
    private var lockFD: Int32 = -1
    private let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Creates the dir with `meta.json`, a queued and an admitted (output captured) event and `output.0` holding
    /// `lines`, and takes the writer's lock.
    init(slotHome: URL, ticket: TestDaemon.SlotTicket, pool: String = "xcode", label: String, worktree: String, lines: [String]) throws {
        let parts = ticket.id.split(separator: ":")
        let seq = Int(parts.last ?? "") ?? 0
        dir = slotHome.appending(path: "v1/live/\(pool)-\(seq)-\(ticket.pid)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let meta: [String: Any] = [
            "formatVersion": 1, "pool": pool, "seq": seq, "pid": Int(ticket.pid), "label": label, "command": "xcodebuild \(label)",
            "project": "demo", "worktree": TestDaemon.canonical(worktree), "weight": 1,
            "enqueuedAt": now.addingTimeInterval(-60).formatted(stamp), "startedAt": now.addingTimeInterval(-60).formatted(stamp),
        ]
        try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]).write(to: dir.appending(path: "meta.json"))
        let lock = dir.appending(path: ".lock").path
        lockFD = open(lock, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
        try append(event: ["at": now.addingTimeInterval(-60).formatted(stamp), "kind": "queued"])
        try append(event: ["at": now.addingTimeInterval(-50).formatted(stamp), "kind": "admitted", "output": "captured"])
        try append(lines: lines)
    }

    deinit { release() }

    func append(lines: [String]) throws {
        try append(text: lines.map { $0 + "\n" }.joined(), to: "output.0")
    }

    /// Writes the exit event (`seconds` = run time) and lets go of the lock: the run is over.
    func finish(exit: Int32, seconds: Double = 50) throws {
        try append(event: ["at": Date().formatted(stamp), "kind": "exit", "exit": Int(exit), "seconds": seconds])
        release()
    }

    private func append(event: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        try append(text: String(decoding: data, as: UTF8.self) + "\n", to: "events.jsonl")
    }

    private func append(text: String, to name: String) throws {
        let url = dir.appending(path: name)
        if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func release() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }
}
