import Darwin
import Foundation
import Synchronization

/// Parallel-testing clones (#1361): `xcodebuild -parallel-testing-*` runs its workers on `Clone N of <device>`, created in
/// its own device set (`~/Library/Developer/XCTestDevices`) and booted ~0.4 s after its `device.plist` appears. A clone
/// of a slimmed private simulator gets the source's off-list (`SimServices.write`, same merge rule) while still shut
/// down; when the run ends, the launchd folder of each clone we wrote is removed once xcodebuild has deleted the clone
/// (it leaves that folder behind). Only clones named after a source the run resolved: never another device's.
public enum SimClones {
    /// Test hook: replaces `~/Library/Developer/XCTestDevices`.
    public static let rootVariable = "XCSLOT_SIM_CLONES_ROOT"

    /// A private simulator whose clones are slimmed: its name (as the clone names it) and its off ids.
    public struct Source: Sendable, Equatable {
        public var name: String
        public var off: [String]

        public init(name: String, off: [String]) {
            self.name = name
            self.off = off
        }
    }

    public enum Event: Sendable, Equatable {
        case slimmed(name: String)
        /// Already booting or booted when first seen: it runs every service.
        case missed(name: String, udid: String)
        case failed(name: String, message: String)
    }

    /// The clone device set as `SimServices.Paths` (its `devicesRoot`), with the usual launchd root.
    public static func paths(environment: [String: String]) -> SimServices.Paths {
        var paths = SimServices.Paths(environment: environment)
        paths.devicesRoot = environment[rootVariable].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/XCTestDevices")
        return paths
    }

    /// An `xcodebuild` test run asking for parallel testing on its command line (a scheme's or test plan's setting is not
    /// read): `-parallel-testing-enabled YES`, or a worker count without `-parallel-testing-enabled NO`.
    public static func mayClone(_ command: [String]) -> Bool {
        guard let build = BuildCommand.parse(command), build.tool == .xcodebuild else { return false }
        let actions = VMRoute.actions(build.arguments)
        guard actions.contains("test") || actions.contains("test-without-building") else { return false }
        var enabled: Bool?
        var counted = false
        var cursor = build.arguments[...]
        while let argument = cursor.popFirst() {
            switch argument {
            case "-parallel-testing-enabled": enabled = cursor.popFirst()?.lowercased() == "yes"
            case "-parallel-testing-worker-count", "-maximum-parallel-testing-workers":
                counted = true
                _ = cursor.popFirst()
            default:
                if ShimLabel.xcodebuildValueFlags.contains(argument) { _ = cursor.popFirst() }
            }
        }
        return enabled ?? counted
    }

    /// `Clone <n> of <name>` -> `<name>`.
    public static func sourceName(cloneName: String) -> String? {
        guard cloneName.hasPrefix("Clone ") else { return nil }
        let rest = cloneName.dropFirst("Clone ".count)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        let number = rest[..<space]
        guard !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber) else { return nil }
        let tail = rest[space...]
        guard tail.hasPrefix(" of ") else { return nil }
        let name = tail.dropFirst(" of ".count)
        return name.isEmpty ? nil : String(name)
    }

    /// The clones one run has seen. Blocking I/O: off the cooperative pool.
    public struct Tracker: Sendable {
        public let paths: SimServices.Paths
        let sources: [String: [String]]
        /// Clones whose file we wrote (or that already said the list).
        public private(set) var written: Set<String> = []
        /// Decided: written, missed, failed or not a clone of a source.
        var settled: Set<String> = []
        /// Folders without a readable `device.plist` at the last scan.
        var waiting: Set<String> = []

        public init(sources: [Source], paths: SimServices.Paths) {
            self.paths = paths
            self.sources = Dictionary(sources.map { ($0.name, $0.off) }, uniquingKeysWith: { first, _ in first })
        }

        /// A clone folder had no `device.plist` yet: scan again soon.
        public var pending: Bool { !waiting.isEmpty }

        public mutating func scan() -> [Event] {
            waiting = []
            guard !sources.isEmpty,
                  let udids = try? FileManager.default.contentsOfDirectory(atPath: paths.devicesRoot.path) else { return [] }
            var events: [Event] = []
            for udid in udids.sorted() where SimServices.isUDID(udid) && !settled.contains(udid) {
                guard let device = Self.device(paths.devicesRoot.appending(path: udid).appending(path: "device.plist")) else {
                    waiting.insert(udid)
                    continue
                }
                settled.insert(udid)
                guard let source = Self.sourceName(of: device.name), let off = sources[source] else { continue }
                guard device.state == SimServices.shutdownState else {
                    events.append(.missed(name: device.name, udid: udid))
                    continue
                }
                switch SimServices.write(udid: udid, off: off, paths: paths) {
                case .written, .unchanged:
                    written.insert(udid)
                    events.append(.slimmed(name: device.name))
                case .notShutDown: events.append(.missed(name: device.name, udid: udid))
                case .failed(let message): events.append(.failed(name: device.name, message: message))
                }
            }
            return events
        }

        /// Removes the launchd folder of each clone we wrote that xcodebuild has deleted (only our own folder, never
        /// through a symlink). Returns their udids.
        @discardableResult
        public func removeLeftovers() -> [String] {
            var removed: [String] = []
            var info = stat()
            for udid in written.sorted() {
                guard lstat(paths.devicesRoot.appending(path: udid).path, &info) != 0, errno == ENOENT else { continue }
                let folder = paths.disabledPlist(udid: udid).deletingLastPathComponent()
                guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
                      (try? FileManager.default.removeItem(at: folder)) != nil else { continue }
                removed.append(udid)
            }
            return removed
        }

        private static func sourceName(of name: String) -> String? { SimClones.sourceName(cloneName: name) }

        private static func device(_ url: URL) -> (name: String, state: Int)? {
            guard let data = StoreFiles.read(url, limit: SimServices.maxPlistBytes),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let name = plist["name"] as? String, let state = plist["state"] as? Int else { return nil }
            return (name, state)
        }
    }
}

/// Watches the clone device set for the life of a run (#1361): a directory source (a new clone folder), a quick rescan
/// while a folder has no `device.plist` yet, and a 1 s backstop. `stop` tears it down and removes the leftovers.
/// Fails open: every problem is a note, never the run's outcome.
public final class SimCloneWatch: Sendable {
    /// Between rescans while a clone folder waits for its `device.plist` (written ~40 ms after the folder).
    static let quickRescan = DispatchTimeInterval.milliseconds(10)
    static let backstop = DispatchTimeInterval.seconds(1)

    private struct State {
        var tracker: SimClones.Tracker
        var sources: [any DispatchSourceProtocol] = []
        var rescanScheduled = false
        var stopped = false
    }

    private let queue = DispatchQueue(label: "xcslot.sim-clones")
    private let state: Mutex<State>
    private let note: @Sendable (String) -> Void

    public init(sources: [SimClones.Source], paths: SimServices.Paths, note: @escaping @Sendable (String) -> Void) {
        state = Mutex(State(tracker: SimClones.Tracker(sources: sources, paths: paths)))
        self.note = note
    }

    /// Arms the watch, then scans once. A missing clone root is created (xcodebuild creates it on first use anyway).
    public func start() {
        let root = state.withLock { $0.tracker.paths.devicesRoot }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let queue = queue
        // Made inside the lock: the sources never leave the state's region.
        state.withLock { state in
            let fd = Darwin.open(root.path, O_EVTONLY | O_CLOEXEC)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: queue)
                source.setEventHandler { [weak self] in self?.scan() }
                source.setCancelHandler { _ = Darwin.close(fd) }
                source.resume()
                state.sources.append(source)
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.backstop, repeating: Self.backstop)
            timer.setEventHandler { [weak self] in self?.scan() }
            timer.resume()
            state.sources.append(timer)
        }
        queue.sync { scan() }
    }

    /// Stops watching (waits for a scan in flight) and removes the launchd folders of written clones that are gone.
    public func stop() {
        let sources = state.withLock { state -> [any DispatchSourceProtocol] in
            state.stopped = true
            defer { state.sources = [] }
            return state.sources
        }
        for source in sources { source.cancel() }
        queue.sync {}
        _ = state.withLock { $0.tracker }.removeLeftovers()
    }

    /// On `queue`.
    private func scan() {
        let events = state.withLock { state -> [SimClones.Event]? in
            guard !state.stopped else { return nil }
            state.rescanScheduled = false
            return state.tracker.scan()
        }
        guard let events else { return }
        for event in events {
            switch event {
            case .slimmed: break
            case .missed(let name, let udid): note("\(name) (\(udid)) booted before it could be slimmed")
            case .failed(let name, let message): note("could not slim \(name) (\(message))")
            }
        }
        let rescan = state.withLock { state -> Bool in
            guard state.tracker.pending, !state.rescanScheduled, !state.stopped else { return false }
            state.rescanScheduled = true
            return true
        }
        if rescan { queue.asyncAfter(deadline: .now() + Self.quickRescan) { [weak self] in self?.scan() } }
    }
}
