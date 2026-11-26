import Foundation

/// Which simulators/devices an `xcodebuild` run needs exclusively (#487): actions that run on the device (`test`,
/// `test-without-building`) lease every `-destination` naming `id=<UDID>`. Builds, name-based destinations and other
/// tools are never leased.
public enum DevicePlan {
    static let deviceActions: Set<String> = ["test", "test-without-building"]

    /// UDIDs to lease for `command` (argv including the tool): upper-cased, deduplicated, sorted (the lease order, so two
    /// multi-device runs never deadlock). Empty unless the tool's base name is `xcodebuild`.
    public static func udids(command: [String]) -> [String] {
        guard runsOnDevice(command: command) else { return [] }
        let arguments = command.dropFirst()
        var udids = Set<String>()
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            guard argument == "-destination", let value = iterator.next() else { continue }
            let pairs = pairs(value)
            // The host Mac (`platform=macOS,id=…`) is no simulator: concurrent Mac test runs stay the pool's call.
            if pairs.contains(where: { $0.key == "platform" && $0.value.lowercased().hasPrefix("macos") }) { continue }
            for pair in pairs where pair.key == "id" {
                let udid = pair.value.uppercased()
                if isValidUDID(udid) { udids.insert(udid) }
            }
        }
        return udids.sorted()
    }

    /// An `xcodebuild` run of a device action (no info flag).
    static func runsOnDevice(command: [String]) -> Bool {
        guard let tool = command.first, URL(fileURLWithPath: tool).lastPathComponent == ShimTool.xcodebuild.rawValue else { return false }
        let arguments = command.dropFirst()
        // Like `ShimPlan`: a bare action word anywhere counts (flag-value parsing can't be exact).
        return !arguments.contains(where: ShimPlan.xcodebuildInfoFlags.contains) && arguments.contains(where: deviceActions.contains)
    }

    /// A `-destination` value's `key=value` pairs, trimmed.
    static func pairs(_ value: String) -> [(key: String, value: String)] {
        value.split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return (parts[0].trimmingCharacters(in: .whitespaces), parts[1].trimmingCharacters(in: .whitespaces))
        }
    }

    /// `udids(command:)` minus the devices this process already holds (`XCSLOT_DEVICES`, set by an outer run).
    public static func toLease(command: [String], environment: [String: String]) -> [String] {
        let held = held(environment)
        return udids(command: command).filter { !held.contains($0) }
    }

    /// `XCSLOT_DEVICES` for a child: inherited plus `adding`, sorted, colon-separated.
    public static func environmentValue(inherited: String?, adding: [String]) -> String {
        (held(["XCSLOT_DEVICES": inherited ?? ""]).union(adding)).sorted().joined(separator: ":")
    }

    static func held(_ environment: [String: String]) -> Set<String> {
        Set((environment["XCSLOT_DEVICES"] ?? "").split(separator: ":").map { $0.uppercased() })
    }

    /// `[A-Za-z0-9-]{1,64}`: the lock file is named after it.
    static func isValidUDID(_ udid: String) -> Bool {
        (1...64).contains(udid.utf8.count) && udid.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }
    }
}

extension WaitMessage {
    /// `xcslot: waiting for device <UDID> (held by project/worktree "label" pid N, 6m)`.
    public static func deviceWaiting(udid: String, holder: DeviceClaim?, now: Date) -> String {
        "xcslot: waiting for device \(udid) (held by \(describe(holder, now: now)))"
    }

    public static func deviceGaveUp(udid: String, holder: DeviceClaim?, after limit: Duration, now: Date) -> String {
        "xcslot: gave up after \(limitText(limit)) waiting for device \(udid) (held by \(describe(holder, now: now)))"
    }

    /// A top-level run waiting for a slot gave its devices to a nested run that holds one (deadlock avoidance).
    public static func deviceYielded(udids: [String]) -> String {
        "xcslot: yielding device \(udids.joined(separator: ", ")) to a run that holds a slot; waiting again"
    }

    /// `project/worktree "label" pid N, 6m`, or `unknown`.
    static func describe(_ claim: DeviceClaim?, now: Date) -> String {
        guard let claim else { return "unknown" }
        return "\(place(project: claim.project, worktree: claim.worktree)) \"\(claim.label)\" pid \(claim.pid), \(age(now.timeIntervalSince(claim.since)))"
    }
}
