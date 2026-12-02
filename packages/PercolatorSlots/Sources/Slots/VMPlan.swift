import Foundation
import SlotsClient

/// Pure decisions of `xcslot vm test` (ADR 0029); the I/O is `Sources/xcslot/VM*.swift`.
public enum VMPlan {
    public static let imagePrefix = "xcslot-golden-"
    public static let clonePrefix = "xcslot-run-"
    public static let keepPrefix = "xcslot-keep-"
    /// Under the checkout root: our DerivedData and results, never copied into the guest.
    public static let directory = ".build/xcslot-vm"

    /// The `Build version` of `xcodebuild -version`'s output.
    public static func xcodeBuild(versionOutput: String) -> String? {
        let prefix = "Build version "
        guard let line = versionOutput.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let build = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        // It becomes a VM name: nothing but what an Xcode build is made of.
        return !build.isEmpty && build.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? build : nil
    }

    public enum Display: Equatable, Sendable {
        case unset, set(String), invalid
    }

    /// `XCSLOT_VM_DISPLAY` (#1185): the clone's `tart set --display` (`<W>x<H>[pt|px]`, 1...16384 each; `pt` on a macOS
    /// guest is a Scale-2 screen, e.g. `1440x900pt` = 2880×1800 pixels). Unset or empty = the image's own.
    public static func display(_ value: String?) -> Display {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return .unset }
        var size = Substring(value)
        if size.hasSuffix("pt") || size.hasSuffix("px") { size = size.dropLast(2) }
        let sides = size.split(separator: "x", omittingEmptySubsequences: false)
        let valid = sides.count == 2 && sides.allSatisfy { side in
            side.count <= 5 && side.allSatisfy { $0.isASCII && $0.isNumber } && (Int(side).map { (1...16384).contains($0) } ?? false)
        }
        return valid ? .set(value) : .invalid
    }

    /// Arguments of the host `xcodebuild build-for-testing`.
    public static func hostBuildArguments(_ build: [String], derivedData: String) -> [String] {
        var arguments: [String] = []
        var expectsValue = false
        for argument in build {
            // An action word is one that isn't the value of a flag known to take one (`-scheme test`): after any other
            // flag it is stripped, since left in, the host would run the tests.
            if !expectsValue, replacedActions.contains(argument) { continue }
            arguments.append(argument)
            expectsValue = !expectsValue && ShimLabel.xcodebuildValueFlags.contains(argument)
        }
        // Last, so a caller's `clean` runs before it, never after.
        arguments.append("build-for-testing")
        // The guest has no signing certificate: ad hoc, wherever the caller says nothing.
        for setting in ["CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=-", "DEVELOPMENT_TEAM="] {
            let key = setting.prefix { $0 != "=" } + "="
            if !build.contains(where: { $0.hasPrefix(key) }) { arguments.append(setting) }
        }
        if !build.contains("-derivedDataPath") { arguments += ["-derivedDataPath", derivedData] }
        return arguments
    }

    private static let replacedActions: Set<String> = ["build", "test", "build-for-testing", "test-without-building"]

    public enum TestRunChoice: Equatable, Sendable {
        case found(String), missing, ambiguous([String])
    }

    /// Which of a products folder's `.xctestrun` files the command means.
    public static func testRun(_ files: [(name: String, modified: Date)], scheme: String?, plan: String?, since: Date) -> TestRunChoice {
        let runs = files.filter { $0.name.hasSuffix(".xctestrun") }
        // This build's own, when it wrote any (a second of slack for coarse file times).
        let fresh = runs.filter { $0.modified >= since.addingTimeInterval(-1) }
        var names = (fresh.isEmpty ? runs : fresh).map(\.name)
        if let scheme {
            let own = names.filter { $0.hasPrefix("\(scheme)_") }
            if !own.isEmpty { names = own }
        }
        if let plan { names = names.filter { $0.contains("_\(plan)_") } }
        guard let first = names.first else { return .missing }
        return names.count == 1 ? .found(first) : .ambiguous(names.sorted())
    }

    /// The caller's `name <value>` (the last one).
    public static func value(of name: String, in arguments: [String]) -> String? {
        guard let index = arguments.lastIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// Nil unless the caller runs `test-without-building` over their own `-xctestrun` (then there is no host build).
    public static func prebuiltTestRun(_ build: [String]) -> String? {
        build.contains("test-without-building") ? value(of: "-xctestrun", in: build) : nil
    }

    /// Arguments of the guest's `xcodebuild`, up to (not including) its `-resultBundlePath`.
    public static func guestTestArguments(_ test: [String], xctestrun: String) -> [String] {
        var arguments = ["test-without-building", "-xctestrun", xctestrun, "-destination", "platform=macOS"]
        var rest = test[...]
        while let argument = rest.popFirst() {
            // The guest writes its own; the caller's path gets a copy on the host.
            if argument == "-resultBundlePath" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        return arguments
    }

    /// The script the guest sources: the caller's `TEST_RUNNER_*` and `XCSLOT_DISABLE=1`.
    public static func guestEnvironmentScript(_ environment: [String: String]) -> String {
        var guest = environment.filter { key, _ in
            key.hasPrefix("TEST_RUNNER_") && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        }
        guest["XCSLOT_DISABLE"] = "1"
        return guest.sorted { ($0.key == "XCSLOT_DISABLE" ? 1 : 0, $0.key) < ($1.key == "XCSLOT_DISABLE" ? 1 : 0, $1.key) }
            .map { "export \($0.key)='\($0.value.replacingOccurrences(of: "'", with: "'\\''"))'\n" }
            .joined()
    }

    /// Why `root` is not copied into a guest, else nil.
    public static func refusedCopyRoot(_ root: String, home: String) -> String? {
        let root = URL(fileURLWithPath: root).standardizedFileURL.pathComponents
        let home = URL(fileURLWithPath: home).standardizedFileURL.pathComponents
        // `/`, the home folder or anything holding it, and folders everything shares (emptied in the guest, copied whole).
        guard root.count > 1, !home.starts(with: root) else {
            return "\(NSString.path(withComponents: root)) is not a checkout (it holds the home folder); run from the project's directory"
        }
        let path = NSString.path(withComponents: root)
        let shared = ["/tmp", "/private/tmp", "/var", "/private/var", "/var/tmp", "/private/var/tmp", "/Applications", "/Volumes",
                      "/Library", "/System", "/usr", "/opt"]
        let personal = ["Desktop", "Documents", "Downloads", "Library"]
        if shared.contains(path) || personal.contains(where: { root == home + [$0] }) {
            return "\(path) is a shared folder, not a checkout; run from the project's directory"
        }
        return nil
    }

    /// Whether a checkout-relative path is copied. `git`: it came from `git ls-files` (ignored files are already out).
    public static func isCopied(_ path: String, git: Bool) -> Bool {
        if "/\(path)/".contains("/\(directory)/") { return false }
        return git || !path.split(separator: "/").contains { [".build", "DerivedData", ".git"].contains(String($0)) }
    }

    /// The paths of `git ls-files -z` output that are copied and still exist.
    public static func gitCopySet(_ output: Data, exists: (String) -> Bool) -> [String] {
        // `ls-files` also lists files deleted but not staged.
        output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.filter { isCopied($0, git: true) && exists($0) }
    }

    /// The `local` VMs of `tart list` output.
    public static func localImages(tartList: String) -> [String] {
        tartList.split(whereSeparator: \.isNewline).compactMap { line in
            let columns = line.split(whereSeparator: \.isWhitespace)
            return columns.count >= 2 && columns[0] == "local" ? String(columns[1]) : nil
        }
    }

    /// `vm<seq>-pid<pid>` for the seat's ticket (`XCSLOT_TICKET`), else `pid<pid>`. The pid makes the name
    /// store-independent (ADR 0030: each Percolator home has its own `vm` pool, whose seqs collide).
    public static func slot(ticket: String?, pid: Int32) -> String {
        if let parts = ticket?.split(separator: ":"), parts.count == 2, parts[0] == "vm", let seq = UInt64(parts[1]) {
            return "vm\(seq)-pid\(pid)"
        }
        return "pid\(pid)"
    }

    /// Leftover clones to delete: ours whose stage is gone. `vm<seq>-pid<n>` and `pid<n>`: the pid is dead. Seat-only
    /// `vm<seq>` (older writers, the shared default store): `liveSeats` doesn't hold it; nil (unreadable, or a store that
    /// isn't the default one, whose seqs aren't theirs) spares them.
    public static func leftoverClones(_ names: [String], liveSeats: Set<UInt64>?, pidAlive: (Int32) -> Bool) -> [String] {
        func dead(_ text: Substring) -> Bool {
            guard text.hasPrefix("pid"), let pid = Int32(text.dropFirst(3)), pid > 0 else { return false }
            return !pidAlive(pid)
        }
        return names.filter { name in
            guard name.hasPrefix(clonePrefix) else { return false }
            let slot = name.dropFirst(clonePrefix.count)
            guard slot.hasPrefix("vm") else { return dead(slot) }
            let parts = slot.dropFirst(2).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard let seq = parts.first.flatMap({ UInt64($0) }) else { return false }
            if parts.count == 2 { return dead(parts[1]) }
            return liveSeats.map { !$0.contains(seq) } ?? false
        }
    }

    /// `XCSLOT_VM_RESULTS_KEEP`; nil = invalid.
    public static func resultsKeep(_ value: String?) -> Int? {
        SlotsVMImages.resultsKeep(value)
    }

    public static let defaultResultsKeep = SlotsVMImages.defaultResultsKeep

    /// Result folders past retention: every stamped one but the newest `keep`, never a live run's.
    public static func staleResults(_ names: [String], keep: Int, isLive: (String) -> Bool) -> [String] {
        let stamped = names.filter { $0.wholeMatch(of: #/[0-9]{8}-[0-9]{6}-.+/#) != nil }.sorted(by: >)
        return stamped.dropFirst(keep).filter { !isLive($0) }.sorted()
    }

    /// A finished guest run's exit status; `note` says why a 0 became 1.
    public static func testExit(status: Int32, log: GuestLog) -> (status: Int32, note: String?) {
        guard status == 0 else { return (status, nil) }
        if !log.ranTests { return (1, "the run reported success but executed no tests") }
        // #882: xcodebuild relaunches a crashed host and exits 0 when the relaunch passes.
        if log.restarted { return (1, "the test host crashed and was relaunched (\"Restarting after unexpected exit\" above)") }
        return (0, nil)
    }

    /// A failed VM step's exit status: xcslot's give-up (75) and watchdog (124) codes pass, anything else is 1.
    public static func stepExit(_ status: Int32) -> Int32 {
        status == 75 || status == 124 ? status : 1
    }
}

/// What the guest's `xcodebuild` output says, read as it streams.
public struct GuestLog: Equatable, Sendable {
    public private(set) var ranTests = false
    public private(set) var restarted = false

    public init() {}

    /// The end of the last chunk: an unfinished line.
    private var partial = Data()

    public mutating func consume(_ data: Data) {
        partial.append(data)
        scan(String(decoding: partial, as: UTF8.self))
        if let newline = partial.lastIndex(of: 0x0A) { partial = Data(partial[partial.index(after: newline)...]) }
        // A huge line without a newline: its tail is enough for either marker.
        if partial.count > 64 * 1024 { partial = Data(partial.suffix(1024)) }
    }

    private mutating func scan(_ text: String) {
        // The summary, or a finished case: parallel testing prints no summary.
        if !ranTests, text.contains(#/(Executed|Test run with) [1-9][0-9]* tests?\b|Test case '[^\n]+' (passed|failed) on /#) {
            ranTests = true
        }
        if text.contains("Restarting after unexpected exit") { restarted = true }
    }
}
