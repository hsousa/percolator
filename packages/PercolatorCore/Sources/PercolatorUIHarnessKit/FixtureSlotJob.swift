import Darwin
import Foundation

/// `FixtureSpec.slotJob` (#708): a running job put in a fixture daemon's `xcslot` store the way `xcslot` would, the iOS
/// lane's counterpart of the Mac harness's `TestDaemon.enqueueSlot` + `SlotTimelineWriter` (formats: the Slots
/// package's `Ticket.swift` and `Timeline.swift`). Owner = a `/bin/sleep` (the daemon's liveness is "pid alive"); the
/// timeline's `.lock` is held (the run is live) until `stop`.
final class FixtureSlotJob: @unchecked Sendable {
    static let pool = "xcode"

    /// `<pool>:<seq>`, the daemon's job id.
    let id: String
    let owner: Process
    private var lockFD: Int32

    private init(id: String, owner: Process, lockFD: Int32) {
        self.id = id
        self.owner = owner
        self.lockFD = lockFD
    }

    /// Dropped without `stop` (a failed fixture start): the owner must not live on as the ticket's holder.
    deinit { stop() }

    /// Spawns the owner, writes its admitted ticket in `slotHome` for `worktree` (canonicalized as the daemon's session
    /// roots) and its live timeline with `lines` as output.
    /// `admitted` false (#1182): a job still waiting its turn (no `admittedAt`, only its `queued` event).
    static func start(
        slotHome: URL, worktree: String, project: String, label: String, lines: [String], admitted: Bool = true
    ) throws -> FixtureSlotJob {
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sleep")
        owner.arguments = ["3600"]
        try owner.run()
        do {
            let (id, fd) = try write(
                slotHome: slotHome, pid: owner.processIdentifier, worktree: canonical(worktree), project: project, label: label,
                lines: lines, now: Date(), admitted: admitted)
            return FixtureSlotJob(id: id, owner: owner, lockFD: fd)
        } catch {
            owner.terminate()
            throw error
        }
    }

    /// Ends the owner and lets go of the timeline. Safe to repeat.
    func stop() {
        if owner.isRunning { owner.terminate() }
        release()
    }

    /// The ticket (`pools/<pool>/tickets/<seq>-<pid>.json`, the next `seq`) and the timeline dir
    /// (`live/<pool>-<seq>-<pid>/`: `meta.json`, queued + admitted events, `output.0`). Returns the job id and the held
    /// lock's descriptor.
    static func write(
        slotHome: URL, pid: Int32, worktree: String, project: String, label: String, lines: [String], now: Date,
        admitted: Bool = true
    ) throws -> (id: String, lockFD: Int32) {
        let fm = FileManager.default
        let poolDir = slotHome.appending(path: "v1/pools/\(pool)", directoryHint: .isDirectory)
        let tickets = poolDir.appending(path: "tickets", directoryHint: .isDirectory)
        try fm.createDirectory(at: tickets, withIntermediateDirectories: true)
        // A pool without `.lock` reads empty (snapshots never create it), so make it as `enqueue` does.
        let poolLock = poolDir.appending(path: ".lock")
        if !fm.fileExists(atPath: poolLock.path) { _ = fm.createFile(atPath: poolLock.path, contents: nil) }
        let seqFile = poolDir.appending(path: "seq")
        let last = (try? String(contentsOf: seqFile, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let seq = last + 1
        try "\(seq)\n".write(to: seqFile, atomically: true, encoding: .utf8)

        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let queued = now.addingTimeInterval(-60).formatted(stamp)
        let common: [String: Any] = [
            "formatVersion": 1, "seq": seq, "pid": Int(pid), "pool": pool, "weight": 1, "project": project, "worktree": worktree,
            "label": label, "command": "xcodebuild \(label)", "enqueuedAt": queued,
        ]
        var ticket = common
        if admitted { ticket["admittedAt"] = now.addingTimeInterval(-50).formatted(stamp) }
        try JSONSerialization.data(withJSONObject: ticket, options: [.sortedKeys])
            .write(to: tickets.appending(path: "\(seq)-\(pid).json"), options: .atomic)

        let dir = slotHome.appending(path: "v1/live/\(pool)-\(seq)-\(pid)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var meta = common
        meta["startedAt"] = queued
        try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]).write(to: dir.appending(path: "meta.json"))
        let fd = open(dir.appending(path: ".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            var events: [[String: Any]] = [["at": queued, "kind": "queued"]]
            if admitted { events.append(["at": now.addingTimeInterval(-50).formatted(stamp), "kind": "admitted", "output": "captured"]) }
            let eventLines = try events.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }
            try Data(eventLines.map { $0 + "\n" }.joined().utf8).write(to: dir.appending(path: "events.jsonl"))
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: dir.appending(path: "output.0"))
        } catch {
            // A half-written timeline must not stay locked (live) for the harness's lifetime.
            flock(fd, LOCK_UN)
            close(fd)
            throw error
        }
        return ("\(pool):\(seq)", fd)
    }

    /// `path` with symlinks resolved (`/tmp` -> `/private/tmp`), else as given.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func release() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }
}
