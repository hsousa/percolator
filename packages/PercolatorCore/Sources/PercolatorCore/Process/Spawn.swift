import Darwin
import Foundation

/// The QoS class a spawned child's main thread starts at (#644). A child spawned with the attribute passes it on to the
/// processes and threads it creates, so an agent's builds and tool commands run at it too. Not a clamp: a tool may
/// still raise its own threads (GCD queues at their own class).
enum SpawnQoS: Sendable, Equatable {
    /// No attribute: the kernel starts the child at default, whatever QoS the spawning thread runs at.
    case `default`
    /// Below the daemon's request handling, above background (never background: on Apple silicon it is E-cores only).
    /// `posix_spawnattr_set_qos_class_np` takes only utility and below (EINVAL for default and above).
    case utility
}

/// The `posix_spawn` setup `ManagedProcess` and `PTYProcess` share; each keeps only its own file actions and flags.
enum Spawn {
    /// Signals reset to their default action in the child (the daemon ignores some, which children would inherit).
    static let resetSignals: [Int32] = [SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGTERM, SIGCHLD, SIGUSR1, SIGUSR2]

    /// For posix_spawn-family calls, which return the errno instead of setting it.
    static func check(_ rc: Int32) throws {
        if rc != 0 { throw ManagedProcessError.spawnFailed(errno: rc) }
    }

    /// For calls that return -1 and set errno (pipe, fcntl).
    @discardableResult
    static func checkSystem(_ rc: Int32) throws -> Int32 {
        if rc == -1 { throw ManagedProcessError.spawnFailed(errno: errno) }
        return rc
    }

    /// `KEY=value` entries, as `envp` wants them (split at the first `=` by the child).
    static func environmentStrings(_ environment: [String: String]) -> [String] {
        environment.map { "\($0.key)=\($0.value)" }
    }

    /// Passes `strings` as a nil-terminated array of C strings (argv/envp shape); frees them when `body` returns or throws.
    static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) throws -> R) rethrows -> R {
        let pointers = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return try body(pointers)
    }

    /// Spawns `path` with `arguments` (argv, argv[0] included) and `environment`. Attributes: `flags` plus SETSIGDEF
    /// (`resetSignals`) and SETSIGMASK (empty mask); `configureActions`/`configureAttributes` add the caller's own file
    /// actions and attributes; `qos` the child's QoS. Everything is destroyed afterwards.
    static func spawn(
        path: String, arguments: [String], environment: [String: String], flags: Int32, qos: SpawnQoS = .default,
        configureActions: (inout posix_spawn_file_actions_t?) throws -> Void,
        configureAttributes: (inout posix_spawnattr_t?) throws -> Void = { _ in }
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try configureActions(&actions)

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(flags | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in resetSignals { sigaddset(&defaults, signal) }
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        if qos == .utility { try check(posix_spawnattr_set_qos_class_np(&attributes, QOS_CLASS_UTILITY)) }
        try configureAttributes(&attributes)

        return try withCStrings(arguments) { argv in
            try withCStrings(environmentStrings(environment)) { envp in
                var pid: pid_t = 0
                try check(posix_spawn(&pid, path, &actions, &attributes, argv, envp))
                return pid
            }
        }
    }
}
