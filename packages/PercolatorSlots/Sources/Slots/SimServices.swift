import Foundation
import SlotsClient

/// Slimming a private simulator (ADR 0045, #1321): launchd in a simulator reads
/// `<launchd root>/com.apple.CoreSimulator.SimDevice.<udid>/disabled.plist` (label -> `true` = disabled) at boot.
/// xcslot merges its labels into that file while the device is shut down, never touching entries it doesn't own:
/// CoreSimulator writes its own (paired-watch daemons `false`). Fails open: a file it can't read is rebuilt, one it can't
/// write is left for the next ensure. Blocking: off the cooperative pool.
public enum SimServices {
    /// Test hook: replaces `/private/var/tmp`.
    public static let launchdRootVariable = "XCSLOT_SIM_LAUNCHD_ROOT"
    /// Test hook: replaces `~/Library/Developer/CoreSimulator/Devices`.
    public static let devicesRootVariable = "XCSLOT_SIM_DEVICES_ROOT"
    /// A larger `disabled.plist` is not CoreSimulator's: rebuilt from nothing.
    static let maxPlistBytes = 256 * 1024
    /// `device.plist` states.
    static let shutdownState = 1
    static let bootedState = 3

    public struct Paths: Sendable, Equatable {
        public var launchdRoot: URL
        public var devicesRoot: URL

        public init(launchdRoot: URL, devicesRoot: URL) {
            self.launchdRoot = launchdRoot
            self.devicesRoot = devicesRoot
        }

        public init(environment: [String: String]) {
            func url(_ name: String) -> URL? { environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
            self.init(
                launchdRoot: url(SimServices.launchdRootVariable) ?? URL(fileURLWithPath: "/private/var/tmp"),
                devicesRoot: url(SimServices.devicesRootVariable)
                    ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Developer/CoreSimulator/Devices"))
        }

        public func disabledPlist(udid: String) -> URL {
            launchdRoot.appending(path: "com.apple.CoreSimulator.SimDevice.\(udid)").appending(path: "disabled.plist")
        }
    }

    public enum DeviceState: Sendable, Equatable {
        case shutdown, booted
        /// Another state (booting, shutting down) or no readable `device.plist`.
        case unknown
    }

    /// The state CoreSimulator records in the device's `device.plist` (no `simctl`).
    public static func deviceState(udid: String, paths: Paths) -> DeviceState {
        guard isUDID(udid),
              let data = StoreFiles.read(paths.devicesRoot.appending(path: udid).appending(path: "device.plist"), limit: maxPlistBytes),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let state = plist["state"] as? Int else { return .unknown }
        switch state {
        case shutdownState: return .shutdown
        case bootedState: return .booted
        default: return .unknown
        }
    }

    /// The off ids an entry resolves to: its stored list, else the built-in defaults.
    public static func off(_ entry: SimRegistry.Entry) -> [String] { entry.servicesOff ?? SlotsSimServices.defaultOff }

    /// `existing` with the table's labels set for `disabled`: each table label in it set `true` (unless an entry already
    /// says `false`: not ours, kept), each other table label we set `true` earlier removed; a retired label we set `true` removed; labels outside the table
    /// untouched. A table label in `live` (#1363: `sim services` ran `launchctl enable`, launchd wrote `false`) is ours either
    /// way: `true` when disabled, else removed.
    public static func merged(_ existing: [String: Any], disabling disabled: Set<String>, live: Set<String> = []) -> [String: Any] {
        var result = existing
        for label in SlotsSimServices.allLabels {
            let current = existing[label] as? Bool
            let ours = current == true || live.contains(label)
            if disabled.contains(label) {
                if current != false || ours { result[label] = true }
            } else if ours, current != nil {
                result[label] = nil
            }
        }
        for label in SlotsSimServices.retiredLabels where existing[label] as? Bool == true { result[label] = nil }
        return result
    }

    /// The current entries of `url`: nil = no file; unreadable, too large or not a dictionary = empty.
    static func entries(at url: URL) -> [String: Any]? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        guard info.st_mode & S_IFMT == S_IFREG, let data = StoreFiles.read(url, limit: maxPlistBytes),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return plist
    }

    public enum WriteOutcome: Sendable, Equatable {
        case written
        /// The file already said it.
        case unchanged
        /// Not shut down: written before its next boot instead.
        case notShutDown
        case failed(String)
    }

    /// Merges `off` into a shut-down device's `disabled.plist` (temp file + rename, the folder created 0700 when missing).
    /// The folder must be ours: a symlink or another user's folder is refused.
    public static func write(udid: String, off: [String], live: Set<String> = [], paths: Paths) -> WriteOutcome {
        // Not a udid (never a path): no state either.
        guard deviceState(udid: udid, paths: paths) == .shutdown else { return .notShutDown }
        let file = paths.disabledPlist(udid: udid)
        let folder = file.deletingLastPathComponent()
        var info = stat()
        if lstat(folder.path, &info) != 0 {
            guard errno == ENOENT, mkdir(folder.path, 0o700) == 0 || errno == EEXIST else {
                return .failed("mkdir \(folder.path): \(String(cString: strerror(errno)))")
            }
            guard lstat(folder.path, &info) == 0 else { return .failed("stat \(folder.path): \(String(cString: strerror(errno)))") }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return .failed("\(folder.path) is not our folder") }
        let existing = entries(at: file)
        let result = merged(existing ?? [:], disabling: SlotsSimServices.disabledLabels(off: off), live: live)
        if let existing, NSDictionary(dictionary: existing).isEqual(to: result) { return .unchanged }
        if existing == nil, result.isEmpty { return .unchanged }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: result, format: .xml, options: 0)
            try StoreFiles.writeAtomically(data, to: file)
            return .written
        } catch {
            return .failed("write \(file.path): \(error.reason)")
        }
    }

    /// The device's file already says `off` (a merge would change nothing).
    public static func matches(udid: String, off: [String], live: Set<String> = [], paths: Paths) -> Bool {
        guard isUDID(udid), let existing = entries(at: paths.disabledPlist(udid: udid)) else { return off.isEmpty }
        return NSDictionary(dictionary: existing).isEqual(
            to: merged(existing, disabling: SlotsSimServices.disabledLabels(off: off), live: live))
    }

    // MARK: drift

    /// The launchd labels a runtime has jobs for: `System/Library/{LaunchDaemons,LaunchAgents,LaunchAngels}/*.plist`
    /// `Label`s under each of its roots (one runtime identifier may have several builds). nil = no root readable.
    public static func runtimeLabels(roots: [String]) -> Set<String>? {
        runtimeJobs(roots: roots).map { Set($0.keys) }
    }

    /// A runtime's launchd job, as `launchctl bootstrap` inside a booted device takes it.
    public struct RuntimeJob: Sendable, Equatable {
        /// Its plist's host path (`<runtime root>/System/Library/<kind>/<file>`): `bootstrap` inside the device refuses the
        /// path seen from inside the simulator for a job with a `UserName` ("No such file or directory").
        public var path: String
        /// False for a job limited to a `PostLogOutSync` session: it never loads in a simulator, not even at boot.
        public var loads: Bool

        public init(path: String, loads: Bool) {
            self.path = path
            self.loads = loads
        }
    }

    /// `runtimeLabels`' jobs by label (the first root listing one wins). nil = no root readable.
    public static func runtimeJobs(roots: [String]) -> [String: RuntimeJob]? {
        var jobs: [String: RuntimeJob] = [:], read = false
        for root in roots {
            for kind in ["LaunchDaemons", "LaunchAgents", "LaunchAngels"] {
                let folder = URL(fileURLWithPath: root).appending(path: "System/Library/\(kind)")
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
                read = true
                for name in names.sorted() where name.hasSuffix(".plist") {
                    guard let data = StoreFiles.read(folder.appending(path: name), limit: maxPlistBytes),
                          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                          let label = plist["Label"] as? String, jobs[label] == nil else { continue }
                    // A string or a list: a job limited to `PostLogOutSync` alone never loads in a simulator.
                    let raw = plist["LimitLoadToSessionType"]
                    let sessions = (raw as? [String]) ?? (raw as? String).map { [$0] } ?? []
                    let loads = sessions.isEmpty || sessions.contains { $0 != "PostLogOutSync" }
                    jobs[label] = RuntimeJob(path: folder.appending(path: name).path, loads: loads)
                }
            }
        }
        return read ? jobs : nil
    }

    // MARK: live start (#1363)

    /// What `startLive` did, each list sorted.
    public struct LiveStart: Sendable, Equatable {
        /// Loaded in launchd now (already, or by the bootstrap).
        public var started: [String] = []
        /// Not loaded now: they start at the next boot.
        public var startsAtNextBoot: [String] = []
        /// Turned on by `launchctl enable`: launchd wrote `false` for each into the device's `disabled.plist`.
        public var enabled: [String] = []

        public init() {}
    }

    /// Starts `labels` in a booted device without a reboot: `launchctl enable system/<label>` (launchd refuses to load a
    /// disabled job, even with `load -F`), then `bootstrap system <path>` unless `print` finds it loaded. A job the
    /// runtime lacks is skipped (drift reports it); one that never loads in a simulator is only enabled and listed in
    /// neither. `launchctl` runs `simctl spawn <udid> launchctl <args>`: true on exit 0. Once `timeUp`, the rest isn't
    /// tried: it starts at the next boot.
    public static func startLive(
        labels: [String], jobs: [String: RuntimeJob], launchctl: ([String]) -> Bool, timeUp: () -> Bool = { false }
    ) -> LiveStart {
        var result = LiveStart()
        for label in Set(labels).sorted() {
            guard let job = jobs[label] else { continue }
            if timeUp() {
                if job.loads { result.startsAtNextBoot.append(label) }
                continue
            }
            if job.loads, launchctl(["print", "system/\(label)"]) {
                result.started.append(label)
                continue
            }
            guard launchctl(["enable", "system/\(label)"]) else {
                if job.loads { result.startsAtNextBoot.append(label) }
                continue
            }
            result.enabled.append(label)
            guard job.loads else { continue }
            // `bootstrap` fails for a job launchd loaded meanwhile: `print` decides.
            _ = launchctl(["bootstrap", "system", job.path])
            if launchctl(["print", "system/\(label)"]) {
                result.started.append(label)
            } else {
                result.startsAtNextBoot.append(label)
            }
        }
        return result
    }

    /// Table labels `labels` lacks, sorted.
    public static func drift(runtimeLabels labels: Set<String>) -> [String] {
        SlotsSimServices.allLabels.subtracting(labels).sorted()
    }

    /// `launchctl print-disabled system`'s `"label" => disabled|enabled` lines.
    public static func parsePrintDisabled(_ text: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=>", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].count > 2, parts[0].hasPrefix("\""), parts[0].hasSuffix("\"") else { continue }
            let label = String(parts[0].dropFirst().dropLast())
            switch parts[1] {
            case "disabled": result[label] = true
            case "enabled": result[label] = false
            default: continue
            }
        }
        return result
    }

    /// Labels `off` disables that launchd doesn't report disabled (`reported` = `parsePrintDisabled`), sorted.
    public static func notApplied(off: [String], reported: [String: Bool]) -> [String] {
        SlotsSimServices.disabledLabels(off: off).filter { reported[$0] != true }.sorted()
    }

    /// A udid as CoreSimulator writes them (hex and dashes): never a path.
    static func isUDID(_ udid: String) -> Bool {
        !udid.isEmpty && udid.count <= 64 && udid.allSatisfy { $0.isHexDigit || $0 == "-" }
    }
}
