import Foundation
import SlotsClient

// Pure decisions behind the `xcslot` CLI (spec §1 CLI): argument parsing, nesting, jobs hint, wait/stderr lines.

/// Bad command line: `xcslot` prints the message and the usage, then exits 64.
public struct UsageError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public struct RunOptions: Sendable, Equatable {
    public var pool = PoolConfig.xcodePool
    public var weight = 1
    /// `--weight auto[:N]` (#687): the run's history suggestion (`WeightSuggestion`) replaces `weight`, which is then
    /// only the fallback.
    public var autoWeight = false
    /// Shown in wait lines and `status`; nil = the command's name.
    public var label: String?
    /// Always set by `CLIParse` (`--max-wait`, `--no-wait` = 0, else `XCSLOT_MAX_WAIT`, else 3600 s).
    public var maxWait: Duration?
    /// Always set by `CLIParse` (`--max-run`, else `XCSLOT_MAX_RUN`, else 60 min); `.zero` = no cap.
    public var maxRun: Duration?
    /// Always set by `CLIParse` (`--max-idle`, else `XCSLOT_MAX_IDLE`, else 10 min); `.zero` = no idle watchdog.
    public var maxIdle: Duration?
    public var command: [String]
    /// `--prioritize-worktree` (#1561): while the run holds its slot, its worktree's waiters go first in the other pools.
    public var lendsPriority = false
    /// The unparsable `XCSLOT_MAX_WAIT` value the default replaced; nil when the variable was valid, unset, or not
    /// consulted (`--max-wait` / `--no-wait` given).
    public var ignoredMaxWait: String?
    /// Same for `XCSLOT_MAX_RUN` / `XCSLOT_MAX_IDLE`.
    public var ignoredMaxRun: String?
    public var ignoredMaxIdle: String?

    public init(
        pool: String = PoolConfig.xcodePool, weight: Int = 1, autoWeight: Bool = false, label: String? = nil, maxWait: Duration? = nil,
        maxRun: Duration? = nil, maxIdle: Duration? = nil, command: [String],
        ignoredMaxWait: String? = nil, ignoredMaxRun: String? = nil, ignoredMaxIdle: String? = nil
    ) {
        self.pool = pool
        self.weight = weight
        self.autoWeight = autoWeight
        self.label = label
        self.maxWait = maxWait
        self.maxRun = maxRun
        self.maxIdle = maxIdle
        self.command = command
        self.ignoredMaxWait = ignoredMaxWait
        self.ignoredMaxRun = ignoredMaxRun
        self.ignoredMaxIdle = ignoredMaxIdle
    }
}

public enum CLICommand: Sendable, Equatable {
    case run(RunOptions)
    /// `status [--json] [--api N] [--pool P] [--no-devices]`: `api` = the JSON version asked for (nil = current).
    /// `devices` false: no device-lock probes (they take free locks for an instant; the daemon's reads).
    case status(json: Bool, pool: String?, api: Int? = nil, devices: Bool = true)
    /// `watch --json [--api N] [--pool P] [--devices]` (ADR 0030): `status --json` lines, one per change, until killed or
    /// its parent exits.
    case watch(pool: String?, api: Int?, devices: Bool)
    /// `api [--json]`: the JSON API versions this binary prints.
    case api(json: Bool)
    /// `history [--json] [--pool P]`: finished queued runs (`RunHistory`).
    case history(json: Bool, pool: String?)
    /// `prioritize <worktree> [--minutes N | --for D] [--exclude P]… [--json [--api N]]`. `--clear` → `worktree` empty,
    /// `clear` true. `duration` nil = the default (30 min).
    case prioritize(worktree: String, duration: Duration?, clear: Bool, exclude: [String] = [], json: Bool = false, api: Int? = nil)
    /// `cancel <pool>:<seq> --json [--api N]`.
    case cancel(pool: String, seq: UInt64, api: Int?)
    /// `budget <pool> <n> --json [--api N]`.
    case budget(pool: String, budget: Int, api: Int?)
    /// `cores <auto|all|fair|N> --json [--api N]` (#1299).
    case cores(SlotsCoresPerBuild, api: Int?)
    /// `follow <pool>:<seq> --json [--api N] [--after CURSOR]` (#1059): the job's timeline, then its changes until it ends.
    case follow(pool: String, seq: UInt64, api: Int?, after: TimelineCursor?)
    /// `timelines --json [--api N]` (#1059): the retained timelines.
    case timelines(api: Int?)
    case simRegister(udid: String, worktree: String?)
    /// `sim list [--json [--api N]] [--inside P] [--gone] [--registry] [--prefix P] [--retention-days N]`.
    case simList(json: Bool, query: SimAPI.Query = SimAPI.Query(), api: Int? = nil)
    case simPrune
    /// `sim ensure --name N --type T [--runtime S] [--worktree PATH]`.
    case simEnsure(name: String, type: String, runtime: String?, worktree: String?)
    /// `xcode list [--json [--api N]]` (ADR 0031): installed Xcodes (`SlotsXcodes`).
    case xcodeList(json: Bool, api: Int?)
    /// `sim ensure --json [--api N] (--name N --type T | --private [--label L] [--type T]) [--runtime S] [--worktree PATH]`.
    case simEnsureJSON(SimAPI.EnsureRequest, api: Int?)
    /// `sim delete --json [--api N] (--udid U… | --inside P | --gone)`.
    case simDelete(SimAPI.DeleteTarget, api: Int?)
    /// `sim expire --json [--api N] [--prefix P] [--retention-days N] [--delete U… | --delete-expired] [--shutdown U…]`.
    case simExpire(SimAPI.ExpireRequest, api: Int?)
    /// `sim import --json [--api N] --from STORE --inside P…`: another store's registry entries for these checkouts.
    case simImport(from: String, inside: [String], api: Int?)
    /// `sim services <udid> --json [--api N] [--off IDS] [--keep IDS] [--defaults] [--check]` (ADR 0045): a registered
    /// simulator's slimmed services; IDS = comma-separated `SlotsSimServices` ids.
    case simServices(SimAPI.ServicesRequest, api: Int?)
    /// `sim services --worktree PATH --json [--api N] [--off IDS] [--keep IDS] [--defaults]` (#1517): the off-list the
    /// checkout's new private simulators start with.
    case simCheckoutServices(SimAPI.CheckoutServicesRequest, api: Int?)
    /// `derived-data delete --json [--api N] (--inside P | --gone)` (#1221).
    case derivedDataDelete(DerivedDataAPI.Target, api: Int?)
    case version
    /// `xcslot shim <tool> -- args…`: what the PATH shims exec; queues or passes through per `ShimPlan`.
    case shim(tool: ShimTool, arguments: [String])
    /// `shim-supports <tool>` (hidden): exit 0 when this binary's `shim` knows the tool; an older one exits 64.
    case shimSupports(ShimTool)
    /// `shims install|uninstall|status [<dir>] [--json [--api N]]`; no directory = the user's (`ShimDirectory.user`).
    case shimsInstall(directory: String?, json: Bool, api: Int?)
    case shimsUninstall(directory: String?, json: Bool, api: Int?)
    case shimsStatus(directory: String?, json: Bool, api: Int?)
    case shimsPath
    /// `cold-state [--] cmd args…` (hidden, #751): the build state `run` would detect for the command.
    case coldState(command: [String])
    /// `vm test <xcodebuild args>` (ADR 0029).
    case vmTest([String])
    /// `vm stage …` (hidden): the part of `vm test` that holds the VM seat.
    case vmStage([String])
    /// `vm build …` (hidden): the host build and the snapshot of its products, under the build's ticket.
    case vmBuild([String])
    /// `vm boot …` (hidden): the boot step, under its own `xcode` ticket.
    case vmBoot([String])
    /// `vm image create|update|status|delete`: the golden images.
    case vmImage(VMImagePlan.Command)
}

public enum CLIParse {
    public static let version = "xcslot 1.0 (store v1)"
    public static let defaultMaxWait = Duration.seconds(3600)
    public static let defaultMaxRun = Duration.seconds(60 * 60)
    public static let defaultMaxIdle = Duration.seconds(10 * 60)
    public static let defaultPriority = Duration.seconds(30 * 60)

    public static let usage = """
        usage: xcslot run [--pool P] [--weight N|auto[:N]] [--label L] [--max-wait D] [--no-wait]
                          [--max-run D] [--max-idle D] [--prioritize-worktree] -- cmd args…
               xcslot status [--json [--api N]] [--pool P] [--no-devices]
               xcslot watch --json [--api N] [--pool P] [--devices]     status JSON lines, one per change
               xcslot api [--json]                                    JSON API versions
               xcslot history [--json] [--pool P]
               xcslot prioritize <worktree> [--minutes N | --for D] [--exclude PATH]… [--json [--api N]]
               xcslot prioritize --clear
               xcslot cancel <pool>:<seq> --json [--api N]
               xcslot budget <pool> <n> --json [--api N]               the pool's budget (config.json), 1–64
               xcslot cores auto|all|fair|N --json [--api N]        cap on a build's -jobs/-j (config.json)
               xcslot follow <pool>:<seq> --json [--api N] [--after CURSOR]   a job's timeline, then JSON lines until it ends
               xcslot timelines --json [--api N]                      retained timelines
               xcslot sim register <udid> [--worktree PATH] | sim prune
               xcslot sim list [--json [--api N]] [--inside P] [--gone] [--registry] [--prefix P] [--retention-days N]
               xcslot sim ensure [--json [--api N]] --name N --type T [--runtime S] [--worktree PATH]
               xcslot sim ensure --json [--api N] --private [--label L] [--type T] [--runtime S] [--worktree PATH]
               xcslot sim delete --json [--api N] (--udid U… | --inside P | --gone)
               xcslot sim expire --json [--api N] [--prefix P] [--retention-days N] [--delete U… | --delete-expired] [--shutdown U…]
               xcslot sim import --json [--api N] --from STORE --inside P…
               xcslot sim services UDID --json [--api N] [--off IDS] [--keep IDS] [--defaults] [--check]   slimmed services
               xcslot sim services --worktree PATH --json [--api N] [--off IDS] [--keep IDS] [--defaults]   for new ones
               xcslot derived-data delete --json [--api N] (--inside P | --gone)   DerivedData of removed checkouts
               xcslot shims install|uninstall|status [<dir>] [--json [--api N]] | shims path
               xcslot xcode list [--json [--api N]]                   installed Xcodes
               xcslot vm test <xcodebuild args…>     run Mac tests in a throwaway Tart VM
               xcslot vm image create|update [--source REF] [--cpu N] [--memory MB]
               xcslot vm image status [--json] | vm image delete [<xcode build>]
               xcslot --version
        D: seconds, or 90s, 30m, 2h.
        --weight auto:N: the weight this label's recent runs used (xcslot history), N until there are enough of them.
        --max-run D (default 60m, XCSLOT_MAX_RUN) / --max-idle D (default 10m, XCSLOT_MAX_IDLE): a run past either is killed, exit 124; 0 disables.
        --prioritize-worktree: only for a lock others wait on, in its own pool (--pool merge): while it is held, this worktree's
        queued builds and tests go first.
        """

    public static func parse(_ args: [String], environment: [String: String]) throws(UsageError) -> CLICommand {
        guard let verb = args.first else { throw UsageError("missing command") }
        var rest = ArgumentCursor(Array(args.dropFirst()))
        switch verb {
        case "run": return .run(try parseRun(&rest, environment: environment))
        case "status":
            let (json, pool, api, devices) = try parseQueueListing(verb, &rest, watch: false)
            if api != nil, !json { throw UsageError("status: --api needs --json") }
            return .status(json: json, pool: pool, api: api, devices: devices)
        case "watch":
            let (json, pool, api, devices) = try parseQueueListing(verb, &rest, watch: true)
            guard json else { throw UsageError("watch: needs --json (it has no text form)") }
            return .watch(pool: pool, api: api, devices: devices)
        case "api":
            var json = false
            while let arg = rest.next() {
                guard arg == "--json" else { throw UsageError("api: unexpected argument '\(arg)'") }
                json = true
            }
            return .api(json: json)
        case "history":
            let (json, pool) = try parseListing(verb, &rest)
            return .history(json: json, pool: pool)
        case "prioritize": return try parsePrioritize(&rest)
        case "cancel": return try parseCancel(&rest)
        case "budget": return try parseBudget(&rest)
        case "cores": return try parseCores(&rest)
        case "follow": return try parseFollow(&rest)
        case "timelines":
            var json = false, api: Int?
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--api": api = try apiVersion(verb, &rest)
                default: throw UsageError("timelines: unexpected argument '\(arg)'")
                }
            }
            guard json else { throw UsageError("timelines: needs --json") }
            return .timelines(api: api)
        case "sim": return try parseSim(&rest)
        case "derived-data": return try parseDerivedData(&rest)
        case "shim": return try parseShim(&rest)
        case "shim-supports": return try parseShimSupports(&rest)
        case "shims": return try parseShims(&rest)
        case "xcode": return try parseXcode(&rest)
        case "vm": return try parseVM(&rest)
        case "cold-state":
            var command = rest.remaining()
            if command.first == "--" { command.removeFirst() }
            guard !command.isEmpty else { throw UsageError("cold-state: missing command") }
            return .coldState(command: command)
        case "--version", "version":
            try rest.expectEnd(verb)
            return .version
        default: throw UsageError("unknown command '\(verb)'")
        }
    }

    /// `[--json] [--api N] [--pool P]` of `status` and `watch`; `--no-devices` only for `status` (which lists them by
    /// default), `--devices` only for `watch` (which doesn't).
    static func parseQueueListing(
        _ verb: String, _ rest: inout ArgumentCursor, watch: Bool
    ) throws(UsageError) -> (json: Bool, pool: String?, api: Int?, devices: Bool) {
        var json = false, pool: String?, api: Int?, devices = !watch
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--pool": pool = try validPool(try rest.value(for: arg))
            case "--api":
                let text = try rest.value(for: arg)
                guard let version = Int(text), version > 0 else { throw UsageError("\(verb): invalid --api '\(text)'") }
                api = version
            case "--devices" where watch: devices = true
            case "--no-devices" where !watch: devices = false
            default: throw UsageError("\(verb): unexpected argument '\(arg)'")
            }
        }
        return (json, pool, api, devices)
    }

    /// `[--json] [--pool P]` of `history`.
    static func parseListing(_ verb: String, _ rest: inout ArgumentCursor) throws(UsageError) -> (json: Bool, pool: String?) {
        var json = false, pool: String?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--pool": pool = try validPool(try rest.value(for: arg))
            default: throw UsageError("\(verb): unexpected argument '\(arg)'")
            }
        }
        return (json, pool)
    }

    /// Printed by the queued `run` path for `RunOptions.ignoredMaxWait`.
    public static func invalidMaxWaitWarning(_ value: String) -> String { "xcslot: ignoring invalid XCSLOT_MAX_WAIT=\(value)" }

    public static func invalidMaxRunWarning(_ value: String) -> String { "xcslot: ignoring invalid XCSLOT_MAX_RUN=\(value)" }

    public static func invalidMaxIdleWarning(_ value: String) -> String { "xcslot: ignoring invalid XCSLOT_MAX_IDLE=\(value)" }

    /// Bare seconds, or a number with `s`, `m` or `h`. Nil for anything else (negative, fractional, overflow).
    public static func duration(_ text: String) -> Duration? {
        var digits = Substring(text.trimmingCharacters(in: .whitespaces))
        var unit = 1
        switch digits.last {
        case "s": unit = 1
        case "m": unit = 60
        case "h": unit = 3600
        default: break
        }
        if digits.last.map({ "smh".contains($0) }) == true { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let value = Int(digits) else { return nil }
        let (seconds, overflow) = value.multipliedReportingOverflow(by: unit)
        return overflow ? nil : .seconds(seconds)
    }

    static func parseRun(_ rest: inout ArgumentCursor, environment: [String: String]) throws(UsageError) -> RunOptions {
        var options = RunOptions(command: [])
        var maxWait: Duration?, maxRun: Duration?, maxIdle: Duration?, noWait = false, sawSeparator = false
        while let arg = rest.next() {
            if arg == "--" {
                sawSeparator = true
                break
            }
            switch arg {
            case "--pool": options.pool = try validPool(try rest.value(for: arg))
            case "--weight":
                let text = try rest.value(for: arg)
                let auto = text == "auto" || text.hasPrefix("auto:")
                let number = text == "auto" ? "1" : auto ? String(text.dropFirst(5)) : text
                guard let weight = Int(number), weight >= 1 else {
                    throw UsageError("--weight must be an integer ≥ 1, auto or auto:N, got '\(text)'")
                }
                options.weight = weight
                options.autoWeight = auto
            case "--label": options.label = try rest.value(for: arg)
            case "--max-wait":
                let text = try rest.value(for: arg)
                guard let value = duration(text) else { throw UsageError("--max-wait: invalid duration '\(text)'") }
                maxWait = value
            case "--max-run":
                let text = try rest.value(for: arg)
                guard let value = duration(text) else { throw UsageError("--max-run: invalid duration '\(text)'") }
                maxRun = value
            case "--max-idle":
                let text = try rest.value(for: arg)
                guard let value = duration(text) else { throw UsageError("--max-idle: invalid duration '\(text)'") }
                maxIdle = value
            case "--no-wait": noWait = true
            case "--prioritize-worktree": options.lendsPriority = true
            default: throw UsageError("run: unexpected argument '\(arg)' (the command goes after --)")
            }
        }
        guard sawSeparator else { throw UsageError("run: missing -- before the command") }
        options.command = rest.remaining()
        guard !options.command.isEmpty else { throw UsageError("run: missing command after --") }
        guard !options.lendsPriority || PoolConfig.canLendPriority(options.pool) else {
            throw UsageError("run: --prioritize-worktree needs a --pool of its own (a lock others wait on), not '\(options.pool)'")
        }
        if noWait {
            options.maxWait = .zero
        } else if let maxWait {
            options.maxWait = maxWait
        } else {
            applyEnvironmentMaxWait(&options, environment: environment)
        }
        applyLimits(&options, maxRun: maxRun, maxIdle: maxIdle, environment: environment)
        return options
    }

    /// Flag > `XCSLOT_MAX_RUN` / `XCSLOT_MAX_IDLE` > default; an unparsable variable is recorded in `ignoredMax…` (only
    /// when it was consulted, i.e. no flag).
    static func applyLimits(_ options: inout RunOptions, maxRun: Duration?, maxIdle: Duration?, environment: [String: String]) {
        (options.maxRun, options.ignoredMaxRun) = limit(flag: maxRun, key: "XCSLOT_MAX_RUN", default: defaultMaxRun, environment: environment)
        (options.maxIdle, options.ignoredMaxIdle) = limit(flag: maxIdle, key: "XCSLOT_MAX_IDLE", default: defaultMaxIdle, environment: environment)
    }

    private static func limit(flag: Duration?, key: String, default fallback: Duration, environment: [String: String]) -> (Duration, String?) {
        if let flag { return (flag, nil) }
        guard let text = environment[key] else { return (fallback, nil) }
        guard let value = duration(text) else { return (fallback, text) }
        return (value, nil)
    }

    /// `XCSLOT_MAX_WAIT` if valid, else the default (recording the unparsable value in `ignoredMaxWait`).
    static func applyEnvironmentMaxWait(_ options: inout RunOptions, environment: [String: String]) {
        if let text = environment["XCSLOT_MAX_WAIT"] {
            options.maxWait = duration(text) ?? defaultMaxWait
            if duration(text) == nil { options.ignoredMaxWait = text }
        } else {
            options.maxWait = defaultMaxWait
        }
    }

    /// Queued execution of a shimmed `command` (the real tool), run from `directory` in the checkout at `root`: xcode
    /// pool, `ShimLabel`, that label's history weight (`auto:1`), `XCSLOT_MAX_WAIT` rules of `run`.
    public static func shimRunOptions(command: [String], environment: [String: String], directory: String, root: String) -> RunOptions {
        var options = RunOptions(autoWeight: true, label: ShimLabel.make(command: command, directory: directory, root: root), command: command)
        applyEnvironmentMaxWait(&options, environment: environment)
        applyLimits(&options, maxRun: nil, maxIdle: nil, environment: environment)
        return options
    }

    static func parseShimSupports(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let name = rest.next(), let tool = ShimTool(rawValue: name) else { throw UsageError("shim-supports: unknown tool") }
        try rest.expectEnd("shim-supports")
        return .shimSupports(tool)
    }

    static func parseShim(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let name = rest.next() else { throw UsageError("shim: missing tool") }
        guard let tool = ShimTool(rawValue: name) else { throw UsageError("shim: unknown tool '\(name)' (xcodebuild, swift or xcrun)") }
        guard rest.next() == "--" else { throw UsageError("shim: missing -- before the arguments") }
        return .shim(tool: tool, arguments: rest.remaining())
    }

    static func parseShims(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let sub = rest.next() else { throw UsageError("shims: missing install|uninstall|status|path") }
        if sub == "path" {
            try rest.expectEnd("shims path")
            return .shimsPath
        }
        guard ["install", "uninstall", "status"].contains(sub) else { throw UsageError("shims: unknown subcommand '\(sub)'") }
        var directory: String?, json = false, api: Int?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("shims \(sub)", &rest)
            default:
                guard directory == nil, !arg.isEmpty, !arg.hasPrefix("-") else {
                    throw UsageError("shims \(sub): unexpected argument '\(arg)'")
                }
                directory = arg
            }
        }
        if api != nil, !json { throw UsageError("shims \(sub): --api needs --json") }
        switch sub {
        case "install": return .shimsInstall(directory: directory, json: json, api: api)
        case "uninstall": return .shimsUninstall(directory: directory, json: json, api: api)
        default: return .shimsStatus(directory: directory, json: json, api: api)
        }
    }

    static func parseXcode(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let sub = rest.next() else { throw UsageError("xcode: missing list") }
        guard sub == "list" else { throw UsageError("xcode: unknown subcommand '\(sub)'") }
        let (json, pool, api, _) = try parseQueueListing("xcode list", &rest, watch: false)
        if pool != nil { throw UsageError("xcode list: unexpected argument '--pool'") }
        if api != nil, !json { throw UsageError("xcode list: --api needs --json") }
        return .xcodeList(json: json, api: api)
    }

    static func parseVM(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let sub = rest.next() else { throw UsageError("vm: missing test|image") }
        if sub == "image" { return .vmImage(try parseVMImage(&rest)) }
        let arguments = rest.remaining()
        switch sub {
        case "test":
            guard !arguments.isEmpty else { throw UsageError("vm test: missing xcodebuild arguments") }
            return .vmTest(arguments)
        case "stage": return .vmStage(arguments)
        case "build": return .vmBuild(arguments)
        case "boot": return .vmBoot(arguments)
        default: throw UsageError("vm: unknown subcommand '\(sub)'")
        }
    }

    static func parseVMImage(_ rest: inout ArgumentCursor) throws(UsageError) -> VMImagePlan.Command {
        guard let verb = rest.next() else { throw UsageError("vm image: missing create|update|status|delete") }
        switch verb {
        case "create": return .create(try parseVMImageOptions(verb, &rest))
        case "update": return .update(try parseVMImageOptions(verb, &rest))
        case "status":
            var json = false, xcode: String?
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--xcode": xcode = try xcodeArgument(&rest)
                default: throw UsageError("vm image status: unexpected argument '\(arg)'")
                }
            }
            return .status(json: json, xcode: xcode)
        case "delete":
            let build = rest.next()
            if let build, !VMImagePlan.isBuild(build) { throw UsageError("vm image delete: not an Xcode build: '\(build)'") }
            try rest.expectEnd("vm image delete")
            return .delete(build: build)
        case "stage": return .stage(rest.remaining())
        default: throw UsageError("vm image: unknown subcommand '\(verb)'")
        }
    }

    private static func parseVMImageOptions(_ verb: String, _ rest: inout ArgumentCursor) throws(UsageError) -> VMImagePlan.Options {
        var options = VMImagePlan.Options()
        while let arg = rest.next() {
            switch arg {
            case "--source":
                let source = try rest.value(for: arg)
                guard !source.isEmpty, !source.hasPrefix("-") else { throw UsageError("--source: invalid ref '\(source)'") }
                options.source = source
            case "--cpu", "--memory":
                let text = try rest.value(for: arg)
                guard let value = Int(text), value > 0 else { throw UsageError("\(arg): not a positive number: '\(text)'") }
                if arg == "--cpu" { options.cpu = value } else { options.memory = value }
            case "--xcode": options.xcode = try xcodeArgument(&rest)
            case "--json": options.json = true
            case "--api":
                let text = try rest.value(for: arg)
                guard let version = Int(text), version > 0 else { throw UsageError("vm image \(verb): invalid --api '\(text)'") }
                options.api = version
            default: throw UsageError("vm image \(verb): unexpected argument '\(arg)'")
            }
        }
        if options.api != nil, !options.json { throw UsageError("vm image \(verb): --api needs --json") }
        return options
    }

    /// `--xcode <version|build|path>`.
    private static func xcodeArgument(_ rest: inout ArgumentCursor) throws(UsageError) -> String {
        let text = try rest.value(for: "--xcode")
        guard !text.isEmpty, !text.hasPrefix("-") else { throw UsageError("--xcode: invalid Xcode '\(text)'") }
        return text
    }

    static func parsePrioritize(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var worktree: String?, duration: Duration?, clear = false, exclude: [String] = [], json = false, api: Int?
        while let arg = rest.next() {
            switch arg {
            case "--clear": clear = true
            case "--for", "--minutes":
                let text = try rest.value(for: arg)
                guard duration == nil else { throw UsageError("prioritize: one of --minutes or --for, once") }
                let value = arg == "--for"
                    ? Self.duration(text) : Int(text).flatMap { $0 > 0 && $0 <= Int.max / 60 ? Duration.seconds($0 * 60) : nil }
                guard let value else { throw UsageError("\(arg): invalid duration '\(text)'") }
                duration = value
            case "--exclude":
                let path = try rest.value(for: arg)
                guard !path.isEmpty else { throw UsageError("--exclude: empty path") }
                exclude.append(path)
            case "--json": json = true
            case "--api": api = try apiVersion("prioritize", &rest)
            default:
                guard worktree == nil, !arg.hasPrefix("-") else { throw UsageError("prioritize: unexpected argument '\(arg)'") }
                worktree = arg
            }
        }
        if clear {
            guard worktree == nil, duration == nil, exclude.isEmpty, !json, api == nil else {
                throw UsageError("prioritize --clear takes no other arguments")
            }
            return .prioritize(worktree: "", duration: nil, clear: true)
        }
        guard let worktree, !worktree.isEmpty else { throw UsageError("prioritize: missing worktree") }
        guard json || api == nil else { throw UsageError("prioritize: --api needs --json") }
        return .prioritize(worktree: worktree, duration: duration, clear: false, exclude: exclude, json: json, api: api)
    }

    static func parseCancel(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var job: (pool: String, seq: UInt64)?, json = false, api: Int?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("cancel", &rest)
            default:
                guard job == nil, !arg.hasPrefix("-") else { throw UsageError("cancel: unexpected argument '\(arg)'") }
                guard let parsed = SlotsJobID.parse(arg) else { throw UsageError("cancel: '\(arg)' is not <pool>:<seq>") }
                job = parsed
            }
        }
        guard let job else { throw UsageError("cancel: missing <pool>:<seq>") }
        guard json else { throw UsageError("cancel: needs --json") }
        return .cancel(pool: job.pool, seq: job.seq, api: api)
    }

    /// A pool may start with `-` or `--` (valid names): every argument but `--json` and `--api` is positional.
    static func parseBudget(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var positionals: [String] = [], json = false, api: Int?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("budget", &rest)
            default:
                guard positionals.count < 2 else { throw UsageError("budget: unexpected argument '\(arg)'") }
                positionals.append(arg)
            }
        }
        guard positionals.count == 2 else { throw UsageError("budget: needs <pool> <n>") }
        let pool = positionals[0], text = positionals[1]
        guard PoolConfig.isValidPoolName(pool) else { throw UsageError("budget: invalid pool '\(pool)' (allowed: [a-z0-9-], 1–64 chars)") }
        let most = SlotsPools.maxBudget(for: pool)
        guard let budget = Int(text), (1...most).contains(budget) else {
            throw UsageError("budget: '\(text)' is not 1–\(most)")
        }
        guard json else { throw UsageError("budget: needs --json") }
        return .budget(pool: pool, budget: budget, api: api)
    }

    static func parseCores(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var setting: SlotsCoresPerBuild?, json = false, api: Int?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("cores", &rest)
            default:
                guard setting == nil, let parsed = SlotsCoresPerBuild(text: arg) else {
                    throw UsageError("cores: '\(arg)' is not default, all, fair or \(SlotsCoresPerBuild.range)")
                }
                setting = parsed
            }
        }
        guard let setting else { throw UsageError("cores: needs default, all, fair or a number") }
        guard json else { throw UsageError("cores: needs --json") }
        return .cores(setting, api: api)
    }

    static func parseFollow(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var job: (pool: String, seq: UInt64)?, json = false, api: Int?, after: TimelineCursor?
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("follow", &rest)
            case "--after":
                let text = try rest.value(for: arg)
                guard let cursor = TimelineCursor(text: text) else { throw UsageError("follow: invalid --after '\(text)'") }
                after = cursor
            default:
                guard job == nil, !arg.hasPrefix("-") else { throw UsageError("follow: unexpected argument '\(arg)'") }
                guard let parsed = SlotsJobID.parse(arg) else { throw UsageError("follow: '\(arg)' is not <pool>:<seq>") }
                job = parsed
            }
        }
        guard let job else { throw UsageError("follow: missing <pool>:<seq>") }
        guard json else { throw UsageError("follow: needs --json (it has no text form)") }
        return .follow(pool: job.pool, seq: job.seq, api: api, after: after)
    }

    static func parseSim(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let sub = rest.next() else { throw UsageError("sim: missing register|list|prune|ensure|delete|expire|import|services") }
        switch sub {
        case "register":
            guard let udid = rest.next(), !udid.hasPrefix("-") else { throw UsageError("sim register: missing udid") }
            var worktree: String?
            while let arg = rest.next() {
                guard arg == "--worktree" else { throw UsageError("sim register: unexpected argument '\(arg)'") }
                worktree = try rest.value(for: arg)
            }
            return .simRegister(udid: udid, worktree: worktree)
        case "list":
            var json = false, api: Int?, query = SimAPI.Query()
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--api": api = try apiVersion("sim list", &rest)
                case "--inside": query.inside = try rest.value(for: arg)
                case "--gone": query.gone = true
                case "--registry": query.registryOnly = true
                case "--prefix": query.prefix = try rest.value(for: arg)
                case "--retention-days": query.retentionDays = try days("sim list", &rest)
                default: throw UsageError("sim list: unexpected argument '\(arg)'")
                }
            }
            // The text list filters by --inside/--gone only: the rest would be ignored silently.
            if !json, api != nil || query.registryOnly || query.prefix != nil || query.retentionDays != nil {
                throw UsageError("sim list: --api, --registry, --prefix and --retention-days need --json")
            }
            return .simList(json: json, query: query, api: api)
        case "prune":
            try rest.expectEnd("sim prune")
            return .simPrune
        case "ensure": return try parseSimEnsure(&rest)
        case "delete":
            var json = false, api: Int?, udids: [String] = [], inside: String?, gone = false
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--api": api = try apiVersion("sim delete", &rest)
                case "--udid": udids.append(try rest.value(for: arg))
                case "--inside": inside = try rest.value(for: arg)
                case "--gone": gone = true
                default: throw UsageError("sim delete: unexpected argument '\(arg)'")
                }
            }
            guard json else { throw UsageError("sim delete: needs --json") }
            switch (udids.isEmpty, inside, gone) {
            case (false, nil, false): return .simDelete(.udids(udids), api: api)
            case (true, let inside?, false) where !inside.isEmpty: return .simDelete(.inside(inside), api: api)
            case (true, nil, true): return .simDelete(.gone, api: api)
            default: throw UsageError("sim delete: give one of --udid, --inside or --gone")
            }
        case "expire":
            var json = false, api: Int?, request = SimAPI.ExpireRequest(), deletes: [String] = [], expired = false
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--api": api = try apiVersion("sim expire", &rest)
                case "--prefix": request.prefix = try rest.value(for: arg)
                case "--retention-days": request.retentionDays = try days("sim expire", &rest)
                case "--delete": deletes.append(try rest.value(for: arg))
                case "--delete-expired": expired = true
                case "--shutdown": request.shutdown.append(try rest.value(for: arg))
                default: throw UsageError("sim expire: unexpected argument '\(arg)'")
                }
            }
            guard json else { throw UsageError("sim expire: needs --json") }
            guard deletes.isEmpty || !expired else { throw UsageError("sim expire: --delete and --delete-expired exclude each other") }
            request.delete = expired ? .expired : deletes.isEmpty ? .none : .udids(deletes)
            return .simExpire(request, api: api)
        case "import":
            var json = false, api: Int?, from: String?, inside: [String] = []
            while let arg = rest.next() {
                switch arg {
                case "--json": json = true
                case "--api": api = try apiVersion("sim import", &rest)
                case "--from": from = try rest.value(for: arg)
                case "--inside": inside.append(try rest.value(for: arg))
                default: throw UsageError("sim import: unexpected argument '\(arg)'")
                }
            }
            guard json else { throw UsageError("sim import: needs --json") }
            guard let from, !from.isEmpty else { throw UsageError("sim import: missing --from") }
            guard !inside.isEmpty else { throw UsageError("sim import: missing --inside") }
            return .simImport(from: from, inside: inside, api: api)
        case "services": return try parseSimServices(&rest)
        default: throw UsageError("sim: unknown subcommand '\(sub)'")
        }
    }

    static func parseSimServices(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let first = rest.next() else { throw UsageError("sim services: missing udid or --worktree") }
        let worktree = first == "--worktree" ? try rest.value(for: first) : nil
        guard worktree?.isEmpty != true, worktree != nil || !first.hasPrefix("-") else {
            throw UsageError("sim services: missing udid or --worktree")
        }
        var json = false, api: Int?, check = false, defaults = false, overrides: [String: Bool] = [:]
        func ids(_ flag: String, _ rest: inout ArgumentCursor) throws(UsageError) -> [String] {
            let list = try rest.value(for: flag).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let unknown = list.first(where: { !SlotsSimServices.isKnown($0) }) {
                throw UsageError("sim services: unknown service id '\(unknown)' (\(SlotsSimServices.ids.joined(separator: ", ")))")
            }
            return list
        }
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("sim services", &rest)
            case "--check": check = true
            case "--defaults": defaults = true
            case "--off": for id in try ids(arg, &rest) { overrides[id] = false }
            case "--keep": for id in try ids(arg, &rest) { overrides[id] = true }
            default: throw UsageError("sim services: unexpected argument '\(arg)'")
            }
        }
        guard json else { throw UsageError("sim services: needs --json") }
        guard !defaults || overrides.isEmpty else { throw UsageError("sim services: --defaults excludes --off and --keep") }
        let change: SimAPI.ServicesRequest.Change = defaults ? .defaults : overrides.isEmpty ? .none : .set(overrides)
        if let worktree {
            guard !check else { throw UsageError("sim services: --check needs a udid") }
            return .simCheckoutServices(SimAPI.CheckoutServicesRequest(worktree: worktree, change: change), api: api)
        }
        return .simServices(SimAPI.ServicesRequest(udid: first, change: change, check: check), api: api)
    }

    static func parseDerivedData(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        guard let sub = rest.next() else { throw UsageError("derived-data: missing delete") }
        guard sub == "delete" else { throw UsageError("derived-data: unknown subcommand '\(sub)'") }
        var json = false, api: Int?, inside: String?, gone = false
        while let arg = rest.next() {
            switch arg {
            case "--json": json = true
            case "--api": api = try apiVersion("derived-data delete", &rest)
            case "--inside": inside = try rest.value(for: arg)
            case "--gone": gone = true
            default: throw UsageError("derived-data delete: unexpected argument '\(arg)'")
            }
        }
        guard json else { throw UsageError("derived-data delete: needs --json") }
        switch (inside, gone) {
        case (let inside?, false) where !inside.isEmpty: return .derivedDataDelete(.inside(inside), api: api)
        case (nil, true): return .derivedDataDelete(.gone, api: api)
        default: throw UsageError("derived-data delete: give one of --inside or --gone")
        }
    }

    static func parseSimEnsure(_ rest: inout ArgumentCursor) throws(UsageError) -> CLICommand {
        var name: String?, typeText: String?, runtimeText: String?, worktree: String?, json = false, api: Int?, isPrivate = false
        var label: String?
        while let arg = rest.next() {
            switch arg {
            case "--name": name = try rest.value(for: arg)
            case "--type": typeText = try rest.value(for: arg)
            case "--runtime": runtimeText = try rest.value(for: arg)
            case "--worktree": worktree = try rest.value(for: arg)
            case "--json": json = true
            case "--api": api = try apiVersion("sim ensure", &rest)
            case "--private": isPrivate = true
            case "--label": label = try rest.value(for: arg)
            default: throw UsageError("sim ensure: unexpected argument '\(arg)'")
            }
        }
        let runtime = runtimeText.flatMap { $0.isEmpty ? nil : $0 }
        let type = typeText.flatMap { $0.isEmpty ? nil : $0 }
        if isPrivate {
            guard json else { throw UsageError("sim ensure: --private needs --json") }
            guard name == nil else { throw UsageError("sim ensure: --private and --name exclude each other") }
            return .simEnsureJSON(
                SimAPI.EnsureRequest(target: .privateFor(label: label.flatMap { $0.isEmpty ? nil : $0 }), type: type, runtime: runtime, worktree: worktree),
                api: api)
        }
        guard label == nil else { throw UsageError("sim ensure: --label needs --private") }
        guard api == nil || json else { throw UsageError("sim ensure: --api needs --json") }
        guard let name, !name.isEmpty else { throw UsageError("sim ensure: missing --name") }
        guard let type else { throw UsageError("sim ensure: missing --type") }
        if json {
            return .simEnsureJSON(SimAPI.EnsureRequest(target: .named(name), type: type, runtime: runtime, worktree: worktree), api: api)
        }
        return .simEnsure(name: name, type: type, runtime: runtime, worktree: worktree)
    }

    static func apiVersion(_ verb: String, _ rest: inout ArgumentCursor) throws(UsageError) -> Int {
        let text = try rest.value(for: "--api")
        guard let version = Int(text), version > 0 else { throw UsageError("\(verb): invalid --api '\(text)'") }
        return version
    }

    static func days(_ verb: String, _ rest: inout ArgumentCursor) throws(UsageError) -> Int {
        let text = try rest.value(for: "--retention-days")
        guard let days = Int(text), days >= 0 else { throw UsageError("\(verb): invalid --retention-days '\(text)'") }
        return days
    }

    static func validPool(_ pool: String) throws(UsageError) -> String {
        guard PoolConfig.isValidPoolName(pool) else { throw UsageError("invalid pool '\(pool)' (allowed: [a-z0-9-], 1–64 chars)") }
        return pool
    }
}

struct ArgumentCursor {
    private var args: [String]
    private var index = 0

    init(_ args: [String]) { self.args = args }

    mutating func next() -> String? {
        guard index < args.count else { return nil }
        defer { index += 1 }
        return args[index]
    }

    /// The value of option `name`; a missing one (or `--`) is a usage error.
    mutating func value(for name: String) throws(UsageError) -> String {
        guard let value = next(), value != "--" else { throw UsageError("\(name) needs a value") }
        return value
    }

    mutating func remaining() -> [String] {
        defer { index = args.count }
        return Array(args[index...])
    }

    func expectEnd(_ context: String) throws(UsageError) {
        guard index >= args.count else { throw UsageError("\(context): unexpected argument '\(args[index])'") }
    }
}

public enum NestingDecision: Equatable, Sendable {
    /// Already holding this pool (re-entrant script): run the command directly.
    case passthrough
    case acquire
    /// Lock-order violation: print the message, exit 64.
    case refuse(String)
}

/// Re-entrancy and lock order (spec §1 Admission, Nesting). Held pools = `XCSLOT_HELD` (colon-separated) plus the pool
/// named by `XCSLOT_TICKET` (`<pool>:<seq>`).
public enum Nesting {
    public static func decide(pool: String, environment: [String: String]) -> NestingDecision {
        var held = Set((environment["XCSLOT_HELD"] ?? "").split(separator: ":").map(String.init))
        if let ticket = environment["XCSLOT_TICKET"], let ticketPool = ticket.split(separator: ":").first {
            held.insert(String(ticketPool))
        }
        if held.contains(pool) { return .passthrough }
        let higher = held.filter { PoolRank.rank($0) > PoolRank.rank(pool) }.sorted { PoolRank.rank($0) < PoolRank.rank($1) }
        guard higher.isEmpty else {
            return .refuse(
                "xcslot: cannot acquire pool \(pool) while holding \(higher.joined(separator: ", ")) "
                    + "(pools are acquired in the order vm, xcode, then others alphabetically)"
            )
        }
        return .acquire
    }
}

/// `XCSLOT_JOBS` (#682): the run's share of the machine at admission, `cores × weight / (used + weight)` where `used` is
/// the weight the other holders ran with. Alone = every core; beside others = its share of what runs with it. Fixed once
/// admitted (a build can't resize), so later admissions overbook at most cores × H(budget) (budget 3: ≈ 1.8×).
/// "Cores per build" (#1299) caps it in the `xcode` pool.
public enum JobsHint {
    /// The most `setting` allows a run of `weight` in a pool of `budget`; nil = no cap.
    public static func cap(_ setting: SlotsCoresPerBuild, cores: Int, weight: Int, budget: Int) -> Int? {
        let weight = max(1, weight), budget = max(1, budget)
        func limited(_ perWeight: Int, over divisor: Int) -> Int {
            let (product, overflow) = perWeight.multipliedReportingOverflow(by: weight)
            return max(1, min(cores, overflow ? cores : product / divisor))
        }
        return switch setting {
        case .all: nil
        case .fair: limited(cores, over: budget)
        case .auto: limited(2 * cores, over: budget)
        case .cores(let count): limited(count, over: 1)
        }
    }

    public static func jobs(cores: Int, weight: Int, used: Int, cap: Int? = nil) -> Int {
        let weight = max(1, weight)
        let share = max(1, cores * weight / (max(0, used) + weight))
        return cap.map { max(1, min($0, share)) } ?? share
    }
}

/// Puts `XCSLOT_JOBS` on the command line (#682): heavy `xcodebuild` actions (`ShimPlan`) get `-jobs N` appended,
/// `swift build|test` get `-j N` after the subcommand; behind `xcrun` too (`BuildCommand`). The caller's own flag wins.
public enum JobsFlag {
    public static func command(_ command: [String], jobs: Int?) -> [String] {
        guard let jobs, let build = BuildCommand.parse(command),
              ShimPlan.decide(tool: build.tool, arguments: build.arguments) == .queue else { return command }
        if build.tool == .xcodebuild {
            return build.arguments.contains("-jobs") ? command : command + ["-jobs", "\(jobs)"]
        }
        let options = build.arguments.dropFirst().prefix { $0 != "--" }
        guard !options.contains(where: isSwiftJobsFlag) else { return command }
        var flagged = command
        // After the subcommand, which follows the tool.
        flagged.insert(contentsOf: ["-j", "\(jobs)"], at: build.index + 2)
        return flagged
    }

    /// An inherited `XCSLOT_JOBS` (nested passthrough): a positive integer, else nil.
    public static func inherited(_ value: String?) -> Int? {
        guard let value, let jobs = Int(value), jobs > 0 else { return nil }
        return jobs
    }

    /// `-j`, `-jN`, `--jobs`, `--jobs=N`.
    static func isSwiftJobsFlag(_ argument: String) -> Bool {
        if argument == "-j" || argument == "--jobs" || argument.hasPrefix("--jobs=") { return true }
        guard argument.hasPrefix("-j") else { return false }
        let rest = argument.dropFirst(2)
        return rest.allSatisfy(\.isNumber) || rest.hasPrefix("=")
    }
}

/// The stderr lines of `xcslot run` (exact formats are in the spec).
public enum WaitMessage {
    /// `xcslot: waiting for xcode (4/4 used, 2nd in line): snout/snt-2 "test --ui" 6m [2], …`; empty when admitted.
    /// Memory gate (#685): `xcslot: waiting for memory (pressure warn, xcode 1/3 used): percolator/ptr-3 "build" 1m [1]`.
    /// Build folder (#815): `xcslot: waiting: <folder> in use by percolator/ptr-3 "build" 1m [1]` (`next for` when the
    /// holder is a waiter ahead that gets in first). Outside build (#1009): `… <folder> in use by a build outside xcslot
    /// (pid 123)`.
    public static func render(pool: String, result: AdmissionResult, now: Date) -> String {
        var line: String
        let holders: [Ticket]
        switch result {
        case .admitted:
            return ""
        case .waiting(let position, let used, let budget, let running):
            line = "xcslot: waiting for \(pool) (\(used)/\(budget) used, \(ordinal(position)) in line)"
            holders = running
        case .waitingForMemory(let level, let used, let budget, let running):
            line = "xcslot: waiting for memory (pressure \(level.rawValue), \(pool) \(used)/\(budget) used)"
            holders = running
        case .waitingForFolder(let folder, let holder):
            return "xcslot: waiting: \(folder) \(folderHolder(holder, now: now))"
        case .waitingForOutsideBuild(let folder, let pid):
            return "xcslot: waiting: \(folder) \(outsideHolder(pid: pid))"
        }
        if !holders.isEmpty {
            line += ": " + holders.map { describe($0, now: now) }.joined(separator: ", ")
        }
        return line
    }

    /// `in use by <describe>` (running) or `next for <describe>` (a waiter ahead that gets in first): who holds a build
    /// folder (#815), in the wait line and `xcslot status`.
    public static func folderHolder(_ holder: Ticket, now: Date) -> String {
        "\(holder.admittedAt == nil ? "next for" : "in use by") \(describe(holder, now: now))"
    }

    /// `in use by a build outside xcslot (pid N)` (#1009), in the wait line and `xcslot status`.
    public static func outsideHolder(pid: Int32) -> String { "in use by a build outside xcslot (pid \(pid))" }

    /// `project/worktree-basename "label" age [weight]`.
    static func describe(_ ticket: Ticket, now: Date) -> String {
        let since = ticket.admittedAt ?? ticket.enqueuedAt
        return "\(place(ticket)) \"\(ticket.displayLabel)\" \(age(now.timeIntervalSince(since))) [\(ticket.weight)]"
    }

    /// `project/worktree-basename`, `?` when neither is known.
    public static func place(_ ticket: Ticket) -> String { place(project: ticket.project, worktree: ticket.worktree) }

    public static func place(project: String, worktree: String) -> String {
        let parts = [project, worktree.isEmpty ? "" : URL(fileURLWithPath: worktree).lastPathComponent].filter { !$0.isEmpty }
        return worktree.isEmpty && project.isEmpty ? "?" : parts.joined(separator: "/")
    }

    public static func ordinal(_ n: Int) -> String {
        if (11...13).contains(n % 100) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    /// Coarse age for wait lines and `status`: `<1m`, `6m`, `1h05m`.
    public static func age(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return "<1m" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h" + twoDigits(minutes % 60) + "m"
    }

    /// Precise elapsed time: `12s`, `4m12s`, `1h02m05s`.
    public static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m" + twoDigits(total % 60) + "s" }
        return "\(total / 3600)h" + twoDigits(total / 60 % 60) + "m" + twoDigits(total % 60) + "s"
    }

    /// `60m` when whole minutes, else `elapsed` (`90s` → `1m30s`).
    static func limitText(_ limit: Duration) -> String {
        let seconds = Int(limit.components.seconds)
        return seconds >= 60 && seconds % 60 == 0 ? "\(seconds / 60)m" : elapsed(TimeInterval(seconds))
    }

    /// stderr line of an exit-124 kill at the run cap.
    public static func exceededMaxRun(_ limit: Duration) -> String { "xcslot: exceeded max run \(limitText(limit)), killed" }

    /// stderr line of an exit-124 kill by the idle watchdog.
    public static func idleKilled(_ limit: Duration) -> String { "xcslot: idle for \(limitText(limit)) (no output, no CPU), killed" }

    /// `status` text next to a running row's elapsed time: `idle 6m` (`idle <1m`; never negative).
    public static func idleStatus(lastActivity: Date, now: Date) -> String { "idle \(age(now.timeIntervalSince(lastActivity)))" }

    /// `idle <age>` for a running row whose holder has an idle watchdog (`maxIdle` set): since the later of its last
    /// published activity and admission. Nil for cap-only runs and tickets without `maxIdle`.
    public static func runningIdle(_ ticket: Ticket, now: Date) -> String? {
        guard ticket.maxIdle != nil, let admittedAt = ticket.admittedAt else { return nil }
        return idleStatus(lastActivity: max(ticket.lastActivityAt ?? admittedAt, admittedAt), now: now)
    }

    /// Printed once after a run's first wait line (#1008): agents whose tool times out would otherwise kill and retry.
    public static let queuedHint =
        "xcslot: queued; this can take a while. Keep waiting or run it in the background; a retry within 10m keeps its place."

    public static func running(after seconds: TimeInterval) -> String { "xcslot: running after \(elapsed(seconds))" }

    /// `xcslot: gave up after 60m waiting for xcode` (whole minutes when exact, else `elapsed`); held by the memory gate
    /// at the end: `xcslot: gave up after 60m waiting for memory (pressure warn, xcode)`.
    public static func gaveUp(pool: String, after limit: Duration, memory: MemoryPressure? = nil, folder: String? = nil) -> String {
        let what = folder ?? memory.map { "memory (pressure \($0.rawValue), \(pool))" } ?? pool
        return "xcslot: gave up after \(limitText(limit)) waiting for \(what)"
    }

    static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
}

/// Change-driven wait lines: a line only when the holders (by `seq`), the position or the usage differ from the last
/// printed one; age alone never reprints.
public struct WaitReporter: Sendable {
    struct Key: Equatable {
        var holders: [UInt64]
        var position: Int
        var used: Int
        var memory: MemoryPressure?
        var folder: String?
        var folderInUse = false
        var outsidePID: Int32?
    }

    public let pool: String
    private var last: Key?

    public init(pool: String) { self.pool = pool }

    public mutating func line(for result: AdmissionResult, now: Date) -> String? {
        let key: Key
        switch result {
        case .admitted: return nil
        case .waiting(let position, let used, _, let holders): key = Key(holders: holders.map(\.seq), position: position, used: used)
        case .waitingForMemory(let level, let used, _, let holders):
            key = Key(holders: holders.map(\.seq), position: 1, used: used, memory: level)
        case .waitingForFolder(let folder, let holder):
            key = Key(holders: [holder.seq], position: 0, used: 0, folder: folder, folderInUse: holder.admittedAt != nil)
        case .waitingForOutsideBuild(let folder, let pid):
            key = Key(holders: [], position: 0, used: 0, folder: folder, outsidePID: pid)
        }
        guard key != last else { return nil }
        last = key
        return WaitMessage.render(pool: pool, result: result, now: now)
    }
}
