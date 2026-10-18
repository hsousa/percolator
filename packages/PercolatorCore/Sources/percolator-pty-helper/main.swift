import Darwin

// percolator-pty-helper <status-fd> <executable> <argv0> [arguments...]
//
// `PTYProcess` spawns this with the terminal's slave as stdin/stdout/stderr, in a new session (POSIX_SPAWN_SETSID), with
// the terminal program's environment, signal defaults and mask already in place. It makes the slave the session's
// controlling terminal (`TIOCSCTTY`, which posix_spawn can't issue) and then execs the program in the same process, so
// the program's pid, process group and session are the helper's. Without a controlling terminal ^C sends no SIGINT and
// a resize sends no SIGWINCH.
//
// `status-fd` is the write end of a close-on-exec pipe. The helper first writes one "+" (its go-ahead); then a successful
// exec closes the pipe (the parent reads EOF), and on failure the helper writes two Int32s, the failed step
// (1: controlling terminal, 2: exec) and errno, then exits 127. Anything else (no go-ahead, a cut-off report) is a failure.
// Nothing here may write to stdout: it is the terminal.

let arguments = CommandLine.arguments
guard arguments.count >= 4, let statusFD = Int32(arguments[1]), statusFD > STDERR_FILENO else {
    let usage = "usage: percolator-pty-helper <status-fd> <executable> <argv0> [arguments...]\n"
    _ = usage.withCString { write(STDERR_FILENO, $0, strlen($0)) }
    _exit(64)
}

// The go-ahead: the arguments made sense and the pipe works. Without it the parent reads an EOF as this helper giving
// up, not as the exec.
var ready: UInt8 = 0x2B  // "+"
guard write(statusFD, &ready, 1) == 1 else { _exit(64) }

func fail(step: Int32, code: Int32) -> Never {
    var report: (Int32, Int32) = (step, code)
    _ = withUnsafeBytes(of: &report) { write(statusFD, $0.baseAddress, $0.count) }
    _exit(127)
}

// The status pipe must not reach the program.
if fcntl(statusFD, F_SETFD, FD_CLOEXEC) == -1 { fail(step: 2, code: errno) }
// posix_spawn's SETSID already made this a session leader; a session leader can't call setsid again.
if getsid(0) != getpid(), setsid() == -1 { fail(step: 1, code: errno) }
if ioctl(STDIN_FILENO, TIOCSCTTY, 0) == -1 { fail(step: 1, code: errno) }

// argv[2] is the program, argv[3...] its argv (argv[0] included); execv keeps this environment.
execv(CommandLine.unsafeArgv[2]!, CommandLine.unsafeArgv + 3)
fail(step: 2, code: errno)
