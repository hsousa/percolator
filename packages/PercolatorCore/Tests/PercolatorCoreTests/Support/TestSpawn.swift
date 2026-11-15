import Darwin
import Foundation

/// The one way a test spawns a raw child (`SpawnInheritanceGuardTests`, #692). Tests run in parallel in one process, so
/// a child that inherits the process's descriptors keeps a peer a concurrent test just closed open: a socketpair or
/// stdin pipe end held by a `sleep 30` makes that test's expected EPIPE never come. `POSIX_SPAWN_CLOEXEC_DEFAULT` gives
/// the child its stdio (`/dev/null`) and the descriptors named in `inheriting` only, as every production spawn path does.
/// Not instantly: any `posix_spawn` copies the whole descriptor table, CLOEXEC ones too, and the exec closes them, so a
/// peer closed meanwhile lives that long: a test asserting on a closed peer waits for the kernel to report it gone (#695).
enum TestSpawn {
    /// Spawns `arguments[0]` with `arguments` as its argv, in the test's process group; the caller reaps it (`reapChild`).
    static func spawn(_ arguments: [String], inheriting: [Int32] = []) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        for fd in inheriting { try check(posix_spawn_file_actions_addinherit_np(&actions, fd)) }
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        try check(posix_spawn(&pid, arguments[0], &actions, &attributes, argv, environ))
        return pid
    }

    /// posix_spawn-family calls return the errno.
    private static func check(_ code: Int32) throws {
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EINVAL) }
    }
}
