import Foundation
import SlotsClient

/// Simulator isolation (#1016, ADR 0027): which `-destination name=…` values of an `xcodebuild` test run are rewritten
/// to the checkout's private simulator. Pure; I/O in `Sources/xcslot`.
public enum SimDestination {
    public static let checkoutVariable = SlotsEnvironment.checkout
    public static let labelVariable = SlotsEnvironment.checkoutLabel
    public static let isolationVariable = SlotsEnvironment.simIsolation
    /// What private simulator names start with (ADR 0030): Percolator's daemons set their own (`ptr-`, `ptr-dev-`).
    public static let prefixVariable = SlotsEnvironment.simPrefix
    public static let defaultPrefix = "xcslot-"
    static let maxLabelLength = 40

    /// The checkout the run's private simulators belong to.
    public struct Checkout: Equatable, Sendable {
        public var path: String
        /// Sanitized (`label(_:)`).
        public var label: String

        public init(path: String, label: String) {
            self.path = path
            self.label = label
        }
    }

    /// One `-destination` value to rewrite.
    public struct Request: Equatable, Sendable {
        /// The value's index in the command.
        public var index: Int
        public var name: String
        /// `OS=`; nil for none or `latest`.
        public var os: String?

        public init(index: Int, name: String, os: String?) {
            self.index = index
            self.name = name
            self.os = os
        }
    }

    /// nil when isolation is off (`XCSLOT_DISABLE=1`, `XCSLOT_SIM_ISOLATION=0`) or `XCSLOT_CHECKOUT` is not an absolute,
    /// existing directory. Unset or empty (#1011: runs outside Percolator), `gitCheckout` (the run's git checkout root,
    /// if any) stands in. The label falls back to that directory's name.
    public static func checkout(environment: [String: String], isDirectory: (String) -> Bool, gitCheckout: String? = nil) -> Checkout? {
        guard environment["XCSLOT_DISABLE"] != "1", environment[isolationVariable] != "0" else { return nil }
        let named = environment[checkoutVariable].flatMap { $0.isEmpty ? nil : $0 }
        guard let path = named ?? gitCheckout, path.hasPrefix("/"), isDirectory(path) else { return nil }
        let name = environment[labelVariable].flatMap { $0.isEmpty ? nil : $0 } ?? URL(fileURLWithPath: path).lastPathComponent
        return Checkout(path: path, label: label(name))
    }

    /// Empty unless the command is an `xcodebuild` run of a device action (as `DevicePlan.udids`).
    public static func requests(command: [String]) -> [Request] {
        guard let build = DevicePlan.deviceRun(command: command) else { return [] }
        var requests: [Request] = []
        var index = build.index + 1
        while index + 1 < command.count {
            guard command[index] == "-destination" else {
                index += 1
                continue
            }
            index += 1
            if let request = request(command[index], at: index) { requests.append(request) }
            index += 1
        }
        return requests
    }

    /// nil = leave the value alone: it has an `id=`, no `name=`, or isn't for the iOS Simulator.
    private static func request(_ value: String, at index: Int) -> Request? {
        let pairs = DevicePlan.pairs(value)
        func first(_ key: String) -> String? { pairs.first { $0.key == key }?.value }
        guard first("id") == nil, first("platform") == "iOS Simulator", let name = first("name"), !name.isEmpty else { return nil }
        let os = first("OS").flatMap { $0.isEmpty || $0 == "latest" ? nil : $0 }
        return Request(index: index, name: name, os: os)
    }

    /// `[A-Za-z0-9-]` (anything else becomes `-`), at most 40 characters: a longer one keeps its start and its end (the
    /// worktree folder, which tells checkouts apart).
    public static func label(_ text: String) -> String {
        let safe = String(text.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        guard safe.count > maxLabelLength else { return safe }
        return String(safe.prefix(maxLabelLength / 2) + safe.suffix(maxLabelLength / 2))
    }

    /// `XCSLOT_SIM_PREFIX`, else (unset or empty) `defaultPrefix`.
    public static func prefix(environment: [String: String]) -> String {
        environment[prefixVariable].flatMap { $0.isEmpty ? nil : $0 } ?? defaultPrefix
    }

    public static func privateName(prefix: String, label: String, name: String) -> String { "\(prefix)\(label)-\(name)" }

    /// The names `worktree`'s private simulator of type `name` may have: `privateName`, else, while another live
    /// checkout holds that one (same folder names), it with a 6-hex-digit hash of `worktree` (the canonical path,
    /// in either Unicode normalization).
    /// An ensure locks both, in this order: the first serializes the checkouts, the second the daemon's expiry.
    public static func privateNames(prefix: String, label: String, name: String, worktree: String) -> [String] {
        let plain = privateName(prefix: prefix, label: label, name: name)
        let hash = String(SimEnsure.hash(worktree.precomposedStringWithCanonicalMapping) & 0xff_ffff, radix: 16)
        return [plain, "\(plain)-\(String(repeating: "0", count: 6 - hash.count))\(hash)"]
    }

    public static func isDeviceType(_ name: String, in catalog: SimCatalog) -> Bool {
        catalog.deviceTypes.contains { $0.name == name }
    }

    /// `command` with the value at each index replaced by the simulator's `id=` destination.
    public static func rewritten(_ command: [String], udids: [Int: String]) -> [String] {
        var command = command
        for (index, udid) in udids where command.indices.contains(index) {
            command[index] = "platform=iOS Simulator,id=\(udid)"
        }
        return command
    }
}

extension WaitMessage {
    public static func simRewritten(name: String, udid: String, privateName: String) -> String {
        "xcslot: name=\(name) -> id=\(udid) (\(privateName))"
    }

    public static func simSkipped(_ why: String) -> String { "xcslot: simulator isolation skipped: \(why)" }

    /// Any slimming note (`SimAPI.prepareServices`, `SlotsSimServices.note`).
    public static func simNote(_ text: String) -> String { "xcslot: \(text)" }

    public static func simNotSlimmed(privateName: String, udid: String, labels: [String]) -> String {
        let shown = labels.prefix(5).joined(separator: ", ") + (labels.count > 5 ? ", …" : "")
        return "xcslot: \(privateName) (\(udid)) booted with \(labels.count) service(s) it should run without (\(shown)); "
            + "the next boot after an ensure applies them"
    }

    public static func simRuntimeMissing(udid: String, privateName: String) -> String {
        "xcslot: the runtime of \(privateName) (\(udid)) is not available; the next run won't reuse it"
    }
}
