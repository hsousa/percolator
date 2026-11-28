import Darwin
import Dispatch
import Foundation

/// Vnode sources on one timeline dir (entries: a new output segment, a rotation) and on the files that grow: events,
/// samples and the newest output segment (4 fds per follow; `meta.json` never changes). Re-armed on every dir event
/// (an older segment's source is dropped). A poll timer reports only what no vnode event shows: the writer's lock going
/// free (a crashed writer changes no file) or a file the sources missed. Files are opened `O_NONBLOCK | O_NOFOLLOW` (a FIFO
/// never blocks the queue, a symlink is not watched). Every source and the state below live on `queue` (#706; moved
/// here from the daemon for `xcslot follow`, #1059).
public final class TimelineWatcher: @unchecked Sendable {
    private let dir: URL
    private let queue = DispatchQueue(label: "xcslot.timeline-watch")
    private let onChange: @Sendable () -> Void
    private var sources: [String: any DispatchSourceFileSystemObject] = [:]
    private var timer: (any DispatchSourceTimer)?
    private var stopped = false
    private var writerGone = false

    public init(dir: URL, interval: Duration, onChange: @escaping @Sendable () -> Void) {
        self.dir = dir
        self.onChange = onChange
        queue.async { [self] in
            guard !stopped else { return }
            rearm()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let tick = DispatchTimeInterval.milliseconds(max(1, Int(interval / .milliseconds(1))))
            timer.schedule(deadline: .now() + tick, repeating: tick)
            timer.setEventHandler { [weak self] in
                guard let self, !stopped else { return }
                if pollTick() { onChange() }
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Returns once the dir and the files that existed at `init` are watched (or the watcher was stopped).
    public func armed() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// One poll (on `queue`): true when it opened a source the vnode events missed or saw the writer's lock go free.
    private func pollTick() -> Bool {
        let added = rearm()
        let gone = !writerGone && !TimelineReader(dir: dir).holderAlive()
        if gone { writerGone = true }
        return added || gone
    }

    /// Runs one poll now; whether it would report a change (tests).
    public func pollNow() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: !stopped && pollTick()) }
        }
    }

    /// The dir, `events.jsonl`, `samples.jsonl` and the newest `output.<n>`; nil when the dir can't be listed.
    private func watched() -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var paths = [dir.path, dir.appending(path: Timeline.eventsFile).path, dir.appending(path: Timeline.samplesFile).path]
        if let newest = names.compactMap(OutputSegments.parseIndex).max() {
            paths.append(dir.appending(path: OutputSegments.fileName(newest)).path)
        }
        return paths
    }

    /// Paths watched now (tests).
    public func watchedPaths() async -> Set<String> {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: Set(sources.keys)) }
        }
    }

    public func stop() {
        queue.async { [self] in
            stopped = true
            timer?.cancel()
            timer = nil
            for source in sources.values { source.cancel() }
            sources = [:]
        }
    }

    /// Watches what `watched()` names now, dropping sources it no longer names. True when it opened a new one. An
    /// unreadable listing (EMFILE, say) changes nothing: dropping every segment source would re-add them as a "change".
    @discardableResult private func rearm() -> Bool {
        guard let paths = watched() else { return false }
        for (path, source) in sources where !paths.contains(path) {
            source.cancel()
            sources[path] = nil
        }
        var added = false
        for path in paths where sources[path] == nil {
            let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            var info = stat()
            let kind = fstat(fd, &info) == 0 ? info.st_mode & S_IFMT : 0
            guard kind == S_IFREG || (path == dir.path && kind == S_IFDIR) else {
                Darwin.close(fd)
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: queue
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source, !stopped else { return }
                if !source.data.isDisjoint(with: [.rename, .delete]) {
                    source.cancel()
                    sources[path] = nil
                }
                rearm()
                onChange()
            }
            source.setCancelHandler { _ = Darwin.close(fd) }
            source.resume()
            sources[path] = source
            added = true
        }
        return added
    }
}
