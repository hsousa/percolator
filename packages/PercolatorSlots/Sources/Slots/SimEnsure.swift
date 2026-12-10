import Foundation

/// What `xcrun simctl list -j` reports: devices (keyed by runtime identifier), device types, runtimes. Decoding is
/// lenient: an entry missing a required field is dropped, the rest kept.
public struct SimCatalog: Sendable, Equatable {
    public struct Device: Sendable, Equatable {
        public var name: String
        public var udid: String
        /// The runtime identifier the device is listed under.
        public var runtime: String
        /// False when its runtime was removed (the device is stranded).
        public var isAvailable: Bool
        /// `state` is `Booted`.
        public var isBooted = false
    }

    public struct DeviceType: Sendable, Equatable {
        public var name: String
        public var identifier: String
    }

    public struct Runtime: Sendable, Equatable {
        public var identifier: String
        public var name: String
        public var version: String
        /// `platform`, else the first word of `name` (older simctl has no `platform`).
        public var platform: String
        public var isAvailable: Bool
        /// Device type identifiers.
        public var supportedDeviceTypes: [String]
        /// Its `runtimeRoot` (the folder its launchd jobs live under); nil when not listed.
        public var root: String? = nil
    }

    public var devices: [Device]
    public var deviceTypes: [DeviceType]
    public var runtimes: [Runtime]

    public struct Unreadable: Error, Sendable {}

    /// The listed devices among `udids` whose runtime isn't installed and available (under the Xcode that listed them).
    /// An unlisted udid is not among them.
    public func onMissingRuntime(_ udids: Set<String>) -> Set<String> {
        let available = Set(runtimes.filter(\.isAvailable).map(\.identifier))
        return Set(devices.filter { udids.contains($0.udid) && !available.contains($0.runtime) }.map(\.udid))
    }

    /// Throws when `data` is not a JSON object.
    public static func parse(_ data: Data) throws -> SimCatalog {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Unreadable() }
        let types: [DeviceType] = (root["devicetypes"] as? [Any] ?? []).compactMap { item in
            guard let item = item as? [String: Any], let name = item["name"] as? String,
                  let identifier = item["identifier"] as? String else { return nil }
            return DeviceType(name: name, identifier: identifier)
        }
        let runtimes: [Runtime] = (root["runtimes"] as? [Any] ?? []).compactMap { item in
            guard let item = item as? [String: Any], let identifier = item["identifier"] as? String else { return nil }
            let name = item["name"] as? String ?? ""
            let supported = (item["supportedDeviceTypes"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["identifier"] as? String }
            return Runtime(
                identifier: identifier, name: name, version: item["version"] as? String ?? "",
                platform: item["platform"] as? String ?? String(name.split(separator: " ").first ?? ""),
                isAvailable: item["isAvailable"] as? Bool ?? false, supportedDeviceTypes: supported,
                root: (item["runtimeRoot"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        var devices: [Device] = []
        for (runtime, list) in (root["devices"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            for item in list as? [Any] ?? [] {
                guard let item = item as? [String: Any], let name = item["name"] as? String, let udid = item["udid"] as? String else { continue }
                devices.append(Device(
                    name: name, udid: udid, runtime: runtime, isAvailable: item["isAvailable"] as? Bool ?? true,
                    isBooted: item["state"] as? String == "Booted"))
            }
        }
        return SimCatalog(devices: devices, deviceTypes: types, runtimes: runtimes)
    }
}

/// What `xcslot sim ensure` does next.
public enum SimEnsurePlan: Sendable, Equatable {
    /// Use the existing simulator; `register` when the registry doesn't already hold it for this worktree.
    case reuse(udid: String, register: Bool)
    /// `simctl create <name> <typeID> <runtimeID>`, then register.
    case create(typeID: String, runtimeID: String, runtimeName: String)
}

public enum SimEnsureError: Error, Sendable, Equatable {
    case unknownType(String)
    /// `--runtime` matches no available runtime.
    case unknownRuntime(String)
    /// No available runtime (the `--runtime` one, else any iOS one) supports the type.
    case noRuntime(type: String, runtime: String?)
    /// The simulator is registered to another worktree that still exists.
    case ownedElsewhere(udid: String, worktree: String)

    public var message: String {
        switch self {
        case .unknownType(let type): "no simulator device type named '\(type)'"
        case .unknownRuntime(let spec): "no available simulator runtime matches '\(spec)'"
        case .noRuntime(let type, nil):
            "no available iOS runtime supports '\(type)' that the active Xcode runs; install one (Xcode > Settings > Components)"
        case .noRuntime(let type, let spec?): "runtime '\(spec)' does not support '\(type)'"
        case .ownedElsewhere(let udid, let worktree): "simulator \(udid) belongs to \(worktree); pick another name"
        }
    }
}

/// A plan and the simulator name it is for.
public struct SimNamedPlan: Sendable, Equatable {
    public var name: String
    public var plan: SimEnsurePlan

    public init(name: String, plan: SimEnsurePlan) {
        self.name = name
        self.plan = plan
    }
}

/// Pure decisions of `xcslot sim ensure` (I/O in `Sources/xcslot/SimCommand.swift`).
public enum SimEnsure {
    /// Name match: available devices called exactly `name` (on the `runtime` spec's runtime when given, else on one
    /// `support` runs: #1065), this worktree's own first, else the newest runtime's. A device on a removed runtime
    /// (`isAvailable` false) counts as missing. The type only matters for a create. Create: the type by name or
    /// identifier, on the `runtime` spec's runtime, else the newest available iOS runtime `support` runs supporting it. Ownership: a registry entry for another worktree
    /// that is not gone (`SimRegistry.worktreeIsGone`, as prune) refuses; one for a gone worktree is adopted.
    public static func plan(
        catalog: SimCatalog, name: String, type: String, runtime spec: String?, registry: [SimRegistry.Entry], worktree: String,
        isDirectory: (String) -> Bool, support: SimRuntimeSupport = .any
    ) throws(SimEnsureError) -> SimEnsurePlan {
        let deviceType = catalog.deviceTypes.first { $0.name == type } ?? catalog.deviceTypes.first { $0.identifier == type }
        let pinned = try spec.map { spec throws(SimEnsureError) -> SimCatalog.Runtime in
            // Platforms share versions (iOS/tvOS 27.0): prefer the runtime supporting the type, then iOS.
            let matching = catalog.runtimes.filter { $0.isAvailable && matches($0, spec) }
            guard let match = matching.first(where: { rt in deviceType.map { rt.supportedDeviceTypes.contains($0.identifier) } ?? false })
                ?? matching.first(where: { $0.platform == "iOS" }) ?? matching.first
            else { throw .unknownRuntime(spec) }
            return match
        }
        let owners = Dictionary(registry.map { ($0.udid, $0.worktree) }, uniquingKeysWith: { $1 })
        // Newest runtime first, but this worktree's own simulator before any other.
        // A pinned runtime is the caller's choice; otherwise only runtimes the active Xcode runs (#1065).
        let existing = catalog.devices
            .filter { $0.name == name && $0.isAvailable }
            .filter { device in pinned.map { device.runtime == $0.identifier } ?? support.supports(runtimeID: device.runtime, in: catalog) }
            .sorted { versionKey(for: $0.runtime, in: catalog) > versionKey(for: $1.runtime, in: catalog) }
        if let device = existing.first(where: { owners[$0.udid] == worktree }) ?? existing.first {
            let owner = owners[device.udid]
            // Same rule as prune: an owner on an unmounted volume is not gone.
            if let owner, owner != worktree, !SimRegistry.worktreeIsGone(owner, isDirectory: isDirectory) {
                throw .ownedElsewhere(udid: device.udid, worktree: owner)
            }
            return .reuse(udid: device.udid, register: owner != worktree)
        }
        // A name another live worktree owns stays refused when its device is on a runtime this Xcode can't run.
        if pinned == nil, let theirs = catalog.devices.first(where: { device in
            guard device.name == name, device.isAvailable, let owner = owners[device.udid], owner != worktree else { return false }
            return !SimRegistry.worktreeIsGone(owner, isDirectory: isDirectory)
        }), let owner = owners[theirs.udid] {
            throw .ownedElsewhere(udid: theirs.udid, worktree: owner)
        }
        guard let deviceType else { throw .unknownType(type) }
        let candidates = pinned.map { [$0] } ?? catalog.runtimes.filter { $0.isAvailable && $0.platform == "iOS" && support.supports($0) }
        guard let chosen = candidates.filter({ $0.supportedDeviceTypes.contains(deviceType.identifier) })
            .max(by: { versionKey($0.version) < versionKey($1.version) })
        else { throw .noRuntime(type: type, runtime: spec) }
        return .create(typeID: deviceType.identifier, runtimeID: chosen.identifier, runtimeName: chosen.name)
    }

    /// `plan` for a checkout's private simulator, picking one of `SimDestination.privateNames`: the checkout's own
    /// plain-named one; else the suffixed name once the checkout has registered it (kept after the other checkout is
    /// gone); else suffixed while another live checkout has an entry under the plain name (whatever the runtime) or the
    /// plain one is refused as `ownedElsewhere`; else plain.
    public static func privatePlan(
        catalog: SimCatalog, prefix: String, label: String, type: String, runtime: String?, registry: [SimRegistry.Entry],
        worktree: String, isDirectory: (String) -> Bool, support: SimRuntimeSupport = .any
    ) throws(SimEnsureError) -> SimNamedPlan {
        let names = SimDestination.privateNames(prefix: prefix, label: label, name: type, worktree: worktree)
        func named(_ name: String) throws(SimEnsureError) -> SimNamedPlan {
            SimNamedPlan(name: name, plan: try plan(
                catalog: catalog, name: name, type: type, runtime: runtime, registry: registry, worktree: worktree,
                isDirectory: isDirectory, support: support))
        }
        let plain: Result<SimNamedPlan, SimEnsureError>
        do throws(SimEnsureError) {
            plain = .success(try named(names[0]))
        } catch {
            plain = .failure(error)
        }
        if case .success(let own) = plain, case .reuse(_, register: false) = own.plan { return own }
        let suffixed = registry.contains { $0.worktree == worktree && $0.name == names[1] }
        let taken = registry.contains {
            $0.name == names[0] && $0.worktree != worktree
                && !SimRegistry.worktreeIsGone($0.worktree, isDirectory: isDirectory)
        }
        if suffixed || taken { return try named(names[1]) }
        if case .failure(.ownedElsewhere) = plain { return try named(names[1]) }
        return try plain.get()
    }

    /// The type an ensure without one gets (#1348): on the newest available iOS runtime `support` runs that supports a
    /// numbered `iPhone N` (a runtime made for unnumbered devices, e.g. foldables, never decides while such one exists;
    /// else the newest with any iPhone), the newest `iPhone N Pro`, else its iPhone with the highest model number. Ranked by
    /// name, never by catalog order (`simctl` lists types newest first, test catalogs oldest first).
    public static func defaultType(in catalog: SimCatalog, support: SimRuntimeSupport = .any) -> String? {
        let iPhones = catalog.deviceTypes.filter { $0.name.hasPrefix("iPhone") }
        let runtimes = catalog.runtimes.filter { $0.isAvailable && $0.platform == "iOS" && support.supports($0) }
            .map { runtime in (runtime, iPhones.filter { runtime.supportedDeviceTypes.contains($0.identifier) }) }
            .filter { !$0.1.isEmpty }
        let newest = { (runtimes: [(SimCatalog.Runtime, [SimCatalog.DeviceType])]) in
            runtimes.max { versionKey($0.0.version) < versionKey($1.0.version) }
        }
        let general = runtimes.filter { $0.1.contains { iPhoneModel($0.name, pro: false) != nil } }
        guard let (_, types) = newest(general) ?? newest(runtimes) else { return nil }
        let pro = types.contains { iPhoneModel($0.name, pro: true) != nil }
        // Model number, then the plain `iPhone N` over its variants (17e, 17 Plus).
        let rank = { (name: String) -> (Int, Int) in
            let model = iPhoneModel(name, pro: pro) ?? -1
            return (model, name == "iPhone \(model)" ? 1 : 0)
        }
        return types.max { rank($0.name) < rank($1.name) }?.name
    }

    /// The model number of `iPhone N…` (`pro`: exactly `iPhone N Pro`); nil for a name without one (iPhone Air).
    static func iPhoneModel(_ name: String, pro: Bool) -> Int? {
        let rest = name.dropFirst("iPhone ".count)
        let digits = rest.prefix { $0.isNumber }
        guard name.hasPrefix("iPhone "), let model = Int(digits) else { return nil }
        guard pro else { return model }
        return rest.dropFirst(digits.count) == " Pro" ? model : nil
    }

    /// `unknownType`'s message naming the valid types: those an available iOS runtime `support` runs supports, by name,
    /// in `simctl`'s order (#1104: an agent asking for a type learns the names from the refusal).
    public static func unknownTypeMessage(_ type: String, in catalog: SimCatalog, support: SimRuntimeSupport = .any) -> String {
        let runtimes = catalog.runtimes.filter { $0.isAvailable && $0.platform == "iOS" && support.supports($0) }
        let supported = Set(runtimes.flatMap(\.supportedDeviceTypes))
        var names: [String] = []
        for type in catalog.deviceTypes where supported.contains(type.identifier) && !names.contains(type.name) {
            names.append(type.name)
        }
        let message = SimEnsureError.unknownType(type).message
        return names.isEmpty ? message : "\(message); device types: \(names.joined(separator: ", "))"
    }

    /// `xcrun` arguments creating the simulator.
    public static func createArguments(name: String, typeID: String, runtimeID: String) -> [String] {
        ["simctl", "create", name, typeID, runtimeID]
    }

    /// The UDID `simctl create` printed; nil when it printed none.
    public static func createdUDID(_ output: Data) -> String? {
        let udid = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return udid.isEmpty || udid.contains(where: \.isWhitespace) ? nil : udid
    }

    /// `--runtime` spec: the identifier, the version (`27.0`) or the name (`iOS 27.0`).
    static func matches(_ runtime: SimCatalog.Runtime, _ spec: String) -> Bool {
        runtime.identifier == spec || runtime.version == spec || runtime.name == spec
    }

    /// A device's runtime version: the catalog's runtime entry, else the digits in its identifier (`…iOS-27-10`).
    static func versionKey(for runtime: String, in catalog: SimCatalog) -> VersionKey {
        catalog.runtimes.first { $0.identifier == runtime && !$0.version.isEmpty }.map { versionKey($0.version) } ?? versionKey(runtime)
    }

    /// The numbers in `text`, in order, compared as numbers (27.10 > 27.2); none -> `[]`.
    public static func versionKey(_ text: String) -> VersionKey {
        VersionKey(text.split { !$0.isNumber }.compactMap { Int($0) })
    }

    /// The store file serializing ensures of one simulator name: `.sim-ensure-<FNV-1a 64 of the name, hex>`.
    public static func lockName(for name: String) -> String { ".sim-ensure-" + String(hash(name), radix: 16) }

    /// FNV-1a 64.
    static func hash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// Numeric version parts, compared lexicographically (`[27]` < `[27, 0, 1]`).
public struct VersionKey: Sendable, Comparable, ExpressibleByArrayLiteral {
    public var parts: [Int]
    public init(arrayLiteral elements: Int...) { parts = elements }
    public init(_ parts: [Int]) { self.parts = parts }
    public static func < (lhs: VersionKey, rhs: VersionKey) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}
