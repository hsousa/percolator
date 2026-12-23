import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

/// What runs in a terminal's foreground (#1392), as `TerminalInfo.program` reports it: most specific name first, launchers
/// unwrapped (`bash deploy.sh` -> `["deploy.sh", "bash"]`, `npx vite` -> `["vite", "npx"]`). Only program, script and
/// module names leave the daemon, never other arguments (they can carry secrets).
enum ForegroundProgram {
    /// The names for a process running `executable` with `arguments` (argv, `arguments[0]` the name it was invoked by);
    /// nil for a shell at its prompt or nothing usable. Bounded by `TerminalProgram.bounded`.
    static func names(executable: String, arguments: [String]) -> [String]? {
        let arguments = titleWords(executable: executable, arguments: arguments) ?? arguments
        return TerminalProgram.bounded(unwrapped(executable: executable, arguments: arguments, depth: 0))
    }

    /// A process title (#1393) as the command line it shows: npm sets its own to `npm run dev --token=x`, which replaces
    /// `arguments[0]` and blanks the rest, so taken as a name it would leak arguments. Nil when `arguments[0]` is a name,
    /// spaces and all (`My Tool`).
    private static func titleWords(executable: String, arguments: [String]) -> [String]? {
        guard let title = arguments.first, title.contains(where: \.isWhitespace), arguments.dropFirst().allSatisfy(\.isEmpty),
              title != executable, title != basename(executable) else { return nil }
        var words = title.split(whereSeparator: \.isWhitespace).map(String.init)
        // `nginx: master process nginx`
        if let first = words.first, first.hasSuffix(":") { words[0].removeLast() }
        return words
    }

    /// The names for the terminal's foreground process group `group`: its leader's, else (the leader gone, or a forked
    /// subshell that names nothing, as in `{ make; say done }`) the first of its lowest-pid members that names something.
    static func read(group: pid_t) -> [String]? {
        read(group: group, members: members(of:), arguments: arguments(of:))
    }

    static func read(
        group: pid_t, members: (pid_t) -> [pid_t], arguments: (pid_t) -> (String, [String])?
    ) -> [String]? {
        for pid in ([group] + members(group).filter({ $0 != group }).sorted()).prefix(maxMembers) {
            if let (executable, arguments) = arguments(pid), let names = names(executable: executable, arguments: arguments) {
                return names
            }
        }
        return nil
    }

    // MARK: Names

    /// Shells: at their prompt they run nothing of their own.
    private static let shells: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "mksh", "tcsh", "csh", "nu", "xonsh", "elvish", "pwsh", "ion",
    ]
    /// Shell options that take the next argument.
    private static let shellValued: Set<String> = ["-o", "+o", "-O", "+O", "--rcfile", "--init-file"]
    /// The name a program is known by, for one its wrapper runs under another: macOS framework Pythons re-execute
    /// `Python.app`, `brew` and `gcloud` a script.
    private static let aliases = [
        "claude-code": "claude", "Python": "python", "brew.sh": "brew", "brew.rb": "brew", "gcloud.py": "gcloud",
    ]

    /// Per interpreter: options that take the next argument, and options that run inline code (no script follows).
    private static let interpreters: [String: (valued: Set<String>, eval: Set<String>)] = [
        "python": (["-W", "-X", "-Q"], ["-c"]),
        "node": (["-r", "--require", "--import", "--loader", "--experimental-loader", "--env-file", "--conditions", "-C"],
                 ["-e", "--eval", "-p", "--print"]),
        "ruby": (["-I", "-r", "-C", "-E", "--encoding"], ["-e"]),
        "perl": (["-I", "-M", "-m"], ["-e", "-E"]),
        "php": (["-c", "-d", "-S", "-t", "-z"], ["-r"]),
        "lua": (["-l"], ["-e"]),
        "bun": (["--cwd", "--config", "-c", "--env-file", "--preload", "-r"], ["-e", "--eval", "-p", "--print"]),
        "deno": (["--config", "-c", "--import-map", "--env-file", "--location", "--cert"], ["eval"]),
    ]
    /// Run a package's binary: `npx vite`.
    private static let packageRunners: Set<String> = ["npx", "bunx", "pnpx", "uvx"]
    /// Package runner options that take the next argument (`-c`/`--call` runs a command line: no package follows).
    private static let packageValued: Set<String> = [
        "-p", "--package", "-c", "--call", "--registry", "--cache", "--userconfig", "--prefix",
        "--from", "--with", "--python", "--index-url", "--extra-index-url", "--index",
    ]
    /// Package managers whose `exec`/`dlx`/`x` subcommand runs a package's binary.
    private static let packageManagers: Set<String> = ["npm", "pnpm", "yarn"]

    private static func unwrapped(executable: String, arguments: [String], depth: Int) -> [String] {
        guard depth < 4 else { return [] }
        var invoked = basename(arguments.first ?? "")
        while invoked.hasPrefix("-") { invoked.removeFirst() }
        if invoked.isEmpty { invoked = basename(executable) }
        let name = canonical(invoked)
        let rest = Array(arguments.dropFirst())

        if shells.contains(name) {
            // Options end at the script (its own arguments are never looked at) or `--`.
            var index = 0
            while index < rest.count {
                let argument = rest[index]
                if argument == "--" {
                    index += 1
                    break
                }
                if isShellCommandOption(argument) {
                    let command = index + 1 < rest.count ? rest[index + 1] : ""
                    return firstCommandWord(command).flatMap(operandName).map { [canonical($0), name] } ?? [name]
                }
                if shellValued.contains(argument) {
                    index += 2
                } else if argument.hasPrefix("-") || argument.hasPrefix("+") {
                    index += 1
                } else {
                    break
                }
            }
            guard index < rest.count else { return [] }
            return operandName(rest[index]).map { [canonical($0), name] } ?? [name]
        }
        if let options = interpreters[name] {
            var operands = rest[...]
            if name == "bun" || name == "deno" {
                if name == "bun", operands.first == "x" {
                    return firstOperand(Array(operands.dropFirst()), valued: packageValued).flatMap(packageName).map { [$0, name] } ?? [name]
                }
                if operands.first == "run" || (name == "deno" && operands.first == "serve") { operands = operands.dropFirst() }
                // Any other bare word is a subcommand (`deno task dev`, `bun test`) or a package.json script.
                else if let first = operands.first, !first.hasPrefix("-"), !first.contains("."), !first.contains("/") { return [name] }
            }
            var index = operands.startIndex
            while index < operands.endIndex {
                let argument = operands[index]
                if options.eval.contains(argument) { return [name] }
                if name == "python", argument == "-m" || (argument.hasPrefix("-m") && argument.count > 2) {
                    let module = argument == "-m" ? (index + 1 < operands.endIndex ? operands[index + 1] : "") : String(argument.dropFirst(2))
                    return isNameLike(module) ? [module, name] : [name]
                }
                if options.valued.contains(argument) {
                    index += 2
                    continue
                }
                if argument.hasPrefix("-") {
                    index += 1
                    continue
                }
                return operandName(argument).map { [canonical($0), name] } ?? [name]
            }
            return [name]
        }
        if name == "env" {
            var index = 0
            while index < rest.count, rest[index].hasPrefix("-") || rest[index].contains("=") {
                index += ["-u", "-C", "-P", "-S"].contains(rest[index]) ? 2 : 1
            }
            guard index < rest.count else { return [name] }
            let command = Array(rest[index...])
            return unwrapped(executable: command[0], arguments: command, depth: depth + 1)
        }
        if packageRunners.contains(name) {
            return firstOperand(rest, valued: packageValued).flatMap(packageName).map { [$0, name] } ?? [name]
        }
        if packageManagers.contains(name), let subcommand = rest.first, ["exec", "dlx", "x"].contains(subcommand) {
            return firstOperand(Array(rest.dropFirst()), valued: packageValued).flatMap(packageName).map { [$0, name] } ?? [name]
        }
        return [name]
    }

    /// A script or program operand's name (its basename), unless it doesn't look like one: an address, URL or
    /// assignment (`localhost:8000`, `KEY=value`) is never reported.
    private static func operandName(_ operand: String) -> String? {
        let name = basename(operand)
        return isNameLike(name) ? name : nil
    }

    private static func isNameLike(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(":") && !name.contains("=") && !name.contains("/") && !name.contains("@")
    }

    /// `-c`, or a short-option cluster holding it (`-lc`).
    private static func isShellCommandOption(_ argument: String) -> Bool {
        argument.hasPrefix("-") && !argument.hasPrefix("--") && argument.dropFirst().contains("c")
    }

    /// The first argument that isn't an option (`--` ends options), skipping the values of `valued` options.
    private static func firstOperand(_ arguments: [String], valued: Set<String>) -> String? {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" { return index + 1 < arguments.count ? arguments[index + 1] : nil }
            if valued.contains(argument) {
                index += 2
            } else if argument.hasPrefix("-") || argument.hasPrefix("+") {
                index += 1
            } else {
                return argument
            }
        }
        return nil
    }

    /// The program a `-c` command line starts with: its first word after any `NAME=value` assignments.
    private static func firstCommandWord(_ command: String) -> String? {
        command.split(whereSeparator: \.isWhitespace).lazy.map(String.init).first { !$0.contains("=") }
    }

    /// A package spec's binary name: `vite@5.1.0` -> `vite`, `@scope/tool@1` -> `tool`. Nil for anything else (a path,
    /// a git or tarball URL, `user/repo`), which may carry credentials.
    private static func packageName(_ spec: String) -> String? {
        var name = spec
        if name.hasPrefix("@"), let slash = name.firstIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if let at = name.firstIndex(of: "@") { name = String(name[..<at]) }
        return isNameLike(name) ? canonical(name) : nil
    }

    /// Interpreters installed under versioned names (`python3.12`, macOS's `perl5.34`, `ruby3.3`).
    private static let versioned = ["python", "perl", "ruby", "php", "lua", "node"]

    /// Aliases applied, versioned interpreters folded to their family (`python3.12` -> `python`).
    private static func canonical(_ name: String) -> String {
        if let alias = aliases[name] { return alias }
        for family in versioned where name.hasPrefix(family) {
            let suffix = name.dropFirst(family.count)
            if suffix.allSatisfy({ $0.isNumber || $0 == "." }) { return family }
        }
        return name
    }

    private static func basename(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    }

    // MARK: Processes

    /// Arguments read per process: enough for a launcher, its options and the program it runs.
    private static let maxArguments = 16
    /// Group members looked at per read: the leader and a pipeline's first few commands.
    private static let maxMembers = 8

    /// The members of process group `group` (`proc_listpgrppids`).
    private static func members(of group: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        let bytes = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }

    /// `pid`'s executable path and its first arguments, decoded lossily; the path alone for another user's process
    /// (`sudo`, `top`: setuid root), whose arguments macOS hides. Nil when the process is gone or a zombie.
    private static func arguments(of pid: pid_t) -> (String, [String])? {
        processArguments(of: pid) ?? executablePath(of: pid).map { ($0, []) }
    }

    private static func executablePath(of pid: pid_t) -> String? {
        let bytes = [UInt8](unsafeUninitializedCapacity: 4 * Int(MAXPATHLEN)) { bytes, count in
            count = max(0, Int(proc_pidpath(pid, bytes.baseAddress, UInt32(bytes.count))))
        }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    /// `KERN_PROCARGS2`.
    private static func processArguments(of pid: pid_t) -> (String, [String])? {
        // Sized by `KERN_ARGMAX`, as ps does: asking `KERN_PROCARGS2` for its size isn't reliable.
        var argmaxMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var argmaxSize = MemoryLayout<Int32>.size
        guard sysctl(&argmaxMIB, 2, &argmax, &argmaxSize, nil, 0) == 0, argmax > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        let buffer = [UInt8](unsafeUninitializedCapacity: Int(argmax)) { bytes, count in
            var size = bytes.count
            count = sysctl(&mib, 3, bytes.baseAddress, &size, nil, 0) == 0 ? min(size, bytes.count) : 0
        }
        return parseArguments(buffer)
    }

    /// A `KERN_PROCARGS2` answer: `argc`, the executable path, NUL padding, then `argc` NUL-terminated arguments (empty
    /// ones included; the environment follows and is never read). At most `maxArguments` arguments.
    static func parseArguments(_ buffer: [UInt8]) -> (String, [String])? {
        guard buffer.count > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var rest = buffer[MemoryLayout<Int32>.size...]
        let path = rest.prefix { $0 != 0 }
        guard !path.isEmpty else { return nil }
        rest = rest.dropFirst(path.count).drop { $0 == 0 }
        var arguments: [String] = []
        while arguments.count < min(argc, maxArguments), !rest.isEmpty {
            let argument = rest.prefix { $0 != 0 }
            arguments.append(String(decoding: argument, as: UTF8.self))
            rest = rest.dropFirst(argument.count + 1)
        }
        return (String(decoding: path, as: UTF8.self), arguments)
    }
}

/// Runs `check` when a terminal shows activity (#1392): a poke (output or input) arms one check after `interval`; pokes
/// while armed or during the check lead to one more, so busy output costs one check per interval and an idle terminal
/// none. `poke` is cheap and never blocks (the PTY reader thread calls it).
final class ForegroundProgramProbe: Sendable {
    private struct State {
        var armed = false
        var dirty = false
        var cancelled = false
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    private let interval: Duration
    private let clock: any Clock<Duration>
    private let check: @Sendable () async -> Void

    init(interval: Duration, clock: any Clock<Duration>, check: @escaping @Sendable () async -> Void) {
        self.interval = interval
        self.clock = clock
        self.check = check
    }

    var isArmed: Bool { state.withLock { $0.armed } }

    func poke() {
        let start = state.withLock { state -> Bool in
            guard !state.cancelled else { return false }
            state.dirty = true
            guard !state.armed else { return false }
            state.armed = true
            return true
        }
        guard start else { return }
        let task = Task { await self.run() }
        let cancelled = state.withLock { state -> Bool in
            if !state.cancelled, state.armed { state.task = task }
            return state.cancelled
        }
        if cancelled { task.cancel() }
    }

    /// Stops the pending check (one already running finishes) and ignores later pokes.
    func cancel() {
        let task = state.withLock { state -> Task<Void, Never>? in
            state.cancelled = true
            state.armed = false
            defer { state.task = nil }
            return state.task
        }
        task?.cancel()
    }

    private func run() async {
        while true {
            do { try await clock.sleep(for: interval) } catch { break }
            let proceed = state.withLock { state -> Bool in
                guard !state.cancelled else { return false }
                state.dirty = false
                return true
            }
            guard proceed else { break }
            await check()
            let again = state.withLock { state -> Bool in
                if state.dirty, !state.cancelled { return true }
                state.armed = false
                state.task = nil
                return false
            }
            if !again { return }
        }
        state.withLock { state in
            state.armed = false
            state.task = nil
        }
    }
}
