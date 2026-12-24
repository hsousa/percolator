import Darwin
import Foundation
import SlotsClient

public enum SlotError: Error, Equatable, Sendable {
    /// Pool names are `[a-z0-9-]+` (they become directory names).
    case invalidPool(String)
    /// The ticket was already released.
    case released
    /// The pool's `seq` reached `UInt64.max`.
    case seqExhausted(String)
    /// `config.json` can't be updated (unparseable, wrong shape) or the value is out of range; the file is untouched.
    case invalidConfig(String)
    /// A system call failed: what was attempted, and `errno`.
    case system(String, Int32)
}

/// Pool names, budgets and `config.json` (`{"pools": {"xcode": {"budget": 4}}, "coresPerBuild": "fair"}`).
public enum PoolConfig {
    public static let xcodePool = SlotsPools.xcode
    public static let vmPool = SlotsPools.vm
    public static let testsPool = SlotsPools.tests
    public static let vmTestsPool = SlotsPools.vmTests
    public static let defaultVMBudget = SlotsPools.maxVMBudget
    /// A cautious start, not a benchmark (#1562): test runs beside builds take cores from them.
    public static let defaultTestsBudget = 2
    /// The largest budget `setBudget` writes, but for `vm` (`SlotsPools.maxBudget(for:)`).
    public static let maxBudget = SlotsPools.maxBudget

    /// `run --prioritize-worktree` (#1561) works only in a pool of the caller's own (a lock others wait on): in a built-in
    /// one any build could ask to skip the line.
    public static func canLendPriority(_ pool: String) -> Bool { !SlotsPools.builtIn.contains(pool) }

    public static func isValidPoolName(_ name: String) -> Bool { SlotsPools.isValidName(name) }

    static func validate(_ pool: String) throws {
        guard isValidPoolName(pool) else { throw SlotError.invalidPool(pool) }
    }

    /// The environment variable that overrides `pool`'s budget, if any.
    public static func environmentKey(for pool: String) -> String? {
        switch pool {
        case xcodePool: "XCSLOT_BUDGET"
        case vmPool: "XCSLOT_VM_BUDGET"
        default: nil
        }
    }

    /// Budget without overrides: `xcode` = `max(2, round(cores / 6))`, `vm` = 2, `tests` = 2, `vm-tests` = `maxBudget`
    /// (its `vm` seat is the limit), others 1. From #683's benchmark
    /// (`docs/internals/xcslot.md` Budget data): a clean build or whole test run keeps ~6-10 cores busy and throughput
    /// flattens past ~cores/6 of them at once; more only stretches each run (and whole Core runs flake at 4 on 18 cores).
    public static func defaultBudget(pool: String, cores: Int) -> Int {
        switch pool {
        case xcodePool: SlotsPools.defaultBuilds(cores: cores)
        case vmPool: defaultVMBudget
        case testsPool: defaultTestsBudget
        case vmTestsPool: maxBudget
        default: 1
        }
    }

    /// Active processors (every core type: builds use them all; `JobsHint` splits the same count).
    public static func cores() -> Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }

    static func budget(pool: String, environment: [String: String], configFile: URL, cores: () -> Int) -> Int {
        if let key = environmentKey(for: pool), let text = environment[key],
           let value = Int(text.trimmingCharacters(in: .whitespaces)) {
            return max(1, value)
        }
        if let value = configuredBudget(pool: pool, configFile: configFile) { return max(1, value) }
        return max(1, defaultBudget(pool: pool, cores: cores()))
    }

    /// `pools.<pool>.budget` from `configFile`; nil when missing, not a number, or the file is missing or corrupt.
    public static func configuredBudget(pool: String, configFile: URL) -> Int? {
        guard let data = StoreFiles.read(configFile, limit: StoreFiles.maxConfigBytes),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pools = object["pools"] as? [String: Any],
              let entry = pools[pool] as? [String: Any],
              let budget = entry["budget"] as? NSNumber,
              CFGetTypeID(budget) != CFBooleanGetTypeID() else { return nil }
        let value = budget.doubleValue
        guard value.isFinite, value > Double(Int.min), value < Double(Int.max) else { return nil }
        return Int(value)
    }

    public static let coresPerBuildEnvironmentKey = "XCSLOT_CORES_PER_BUILD"
    private static let coresPerBuildKey = "coresPerBuild"

    /// An invalid variable or file value is ignored.
    static func coresPerBuild(environment: [String: String], configFile: URL) -> SlotsCoresPerBuild {
        if let text = environment[coresPerBuildEnvironmentKey], let setting = SlotsCoresPerBuild(text: text) { return setting }
        guard let data = StoreFiles.read(configFile, limit: StoreFiles.maxConfigBytes),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .auto }
        switch object[coresPerBuildKey] {
        case let text as String: return SlotsCoresPerBuild(text: text) ?? .auto
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            return Int(exactly: number.doubleValue).flatMap { SlotsCoresPerBuild(text: "\($0)") } ?? .auto
        default: return .auto
        }
    }

    /// Sets `coresPerBuild` in `configFile` (`standard` removes it), like `setBudget`: every other key kept.
    public static func setCoresPerBuild(_ setting: SlotsCoresPerBuild, configFile: URL) throws {
        if case .cores(let count) = setting, !SlotsCoresPerBuild.range.contains(count) {
            throw SlotError.invalidConfig("cores per build \(count) is outside \(SlotsCoresPerBuild.range)")
        }
        try update(configFile) { object in
            switch setting {
            case .auto: object[coresPerBuildKey] = nil
            case .all, .fair: object[coresPerBuildKey] = setting.text
            case .cores(let count): object[coresPerBuildKey] = count
            }
        }
    }

    /// Sets `pools.<pool>.budget` in `configFile` (read-modify-write under `.config.lock` beside it, atomic rename),
    /// keeping every other key and pool. A missing file (or directory) is created. Throws `invalidPool`, or
    /// `invalidConfig` for a budget outside 1...`SlotsPools.maxBudget(for:)` or a file that isn't a JSON object with object `pools` and
    /// pool entries (unreadable, unparseable, too large): the file is then untouched.
    public static func setBudget(pool: String, budget: Int, configFile: URL) throws {
        try validate(pool)
        let most = SlotsPools.maxBudget(for: pool)
        guard (1...most).contains(budget) else { throw SlotError.invalidConfig("budget \(budget) is outside 1...\(most)") }
        try update(configFile) { object in
            var pools: [String: Any] = [:]
            if let existing = object["pools"] {
                guard let dictionary = existing as? [String: Any] else { throw SlotError.invalidConfig("pools is not an object") }
                pools = dictionary
            }
            var entry: [String: Any] = [:]
            if let existing = pools[pool] {
                guard let dictionary = existing as? [String: Any] else { throw SlotError.invalidConfig("pools.\(pool) is not an object") }
                entry = dictionary
            }
            entry["budget"] = budget
            pools[pool] = entry
            object["pools"] = pools
        }
    }

    /// Read-modify-write under `.config.lock`, atomic rename; `change` throwing leaves the file untouched.
    private static func update(_ configFile: URL, _ change: (inout [String: Any]) throws -> Void) throws {
        let directory = configFile.deletingLastPathComponent()
        try StoreFiles.createDirectory(directory)
        try FileLock.withLock(at: directory.appending(path: ".config.lock").path) {
            var object = try existingConfig(configFile)
            try change(&object)
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try StoreFiles.writeAtomically(data + Data("\n".utf8), to: configFile)
        }
    }

    /// The parsed file; empty when missing. Anything else that isn't a readable JSON object throws.
    private static func existingConfig(_ file: URL) throws -> [String: Any] {
        let fd: Int32
        do {
            fd = try FileLock.open(file.path, flags: O_RDONLY)
        } catch SlotError.system(_, ENOENT) {
            return [:]
        }
        defer { FileLock.close(fd) }
        guard let data = StoreFiles.read(fd: fd, limit: StoreFiles.maxConfigBytes) else {
            throw SlotError.invalidConfig("config.json can't be read or is over \(StoreFiles.maxConfigBytes) bytes")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SlotError.invalidConfig("config.json is not a JSON object")
        }
        return object
    }
}

public extension Error {
    /// Short human reason for `queue unavailable (…)` and similar lines.
    var reason: String {
        switch self as? SlotError {
        case .system(let what, let code): "\(what): \(String(cString: strerror(code)))"
        case .invalidPool(let pool): "invalid pool \(pool)"
        case .seqExhausted(let pool): "sequence exhausted in pool \(pool)"
        case .released: "ticket released"
        case .invalidConfig(let reason): "invalid config: \(reason)"
        case nil: "\(self)"
        }
    }
}
