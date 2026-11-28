import Darwin
import Dispatch
import Foundation
import Slots
import SlotsClient

/// `xcslot watch --json [--api N] [--pool P] [--devices]` (ADR 0030): `StatusWatch` lines on stdout until SIGTERM, a
/// closed stdout (EPIPE) or its parent's exit (kqueue on the parent pid: a client that dies never leaves a watcher
/// behind, even while nothing changes for hours).
enum WatchCommand {
    static func run(pool: String?, api: Int?, devices: Bool, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        signal(SIGPIPE, SIG_IGN)
        guard let parentExit = ParentExit.arm(queue: .main) else { return ExitCode.ok }
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment), liveness: .cli(environment: environment))
        let watch = StatusWatch(store: store, environment: environment, devices: devices, pool: pool) { line in
            if !StdoutLines.write(line) { exit(ExitCode.ok) }
            return true
        }
        withExtendedLifetime((watch, parentExit)) { dispatchMain() }
    }
}

/// Exits (0) when the parent process does (kqueue on its pid): a client that dies never leaves a long-lived command
/// behind, even while nothing changes for hours.
enum ParentExit {
    /// The armed source (keep it alive); nil when the parent is already gone (reparented).
    static func arm(queue: DispatchQueue) -> (any DispatchSourceProcess)? {
        let parent = getppid()
        guard parent > 1 else { return nil }  // orphaned before it started
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)
        source.setEventHandler { exit(ExitCode.ok) }
        source.resume()
        // The parent may have gone before the source armed: reparented = gone.
        guard getppid() == parent else {
            source.cancel()
            return nil
        }
        return source
    }
}

/// JSON lines on stdout.
enum StdoutLines {
    /// `line` and a newline, whole, to fd 1 (blocking: a slow reader holds the writer back); false once it can't be
    /// written (the reader went away).
    static func write(_ line: String) -> Bool {
        let bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { Darwin.write(1, $0.baseAddress! + offset, bytes.count - offset) }
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR || errno == EAGAIN {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

/// `--api` checks and `xcslot api`.
enum APIVersion {
    /// nil when `api` (nil = current) is supported; else prints why and returns the usage code.
    static func refusal(_ api: Int?) -> Int32? {
        let version = api ?? SlotsAPI.current
        guard !SlotsAPI.supported.contains(version) else { return nil }
        Console.error("xcslot: api \(version) not supported (supported: \(SlotsAPI.supported.map(String.init).joined(separator: ", ")))")
        return ExitCode.usage
    }

    /// One version per line, or `{"current":1,"supported":[1]}`.
    static func list(json: Bool) -> Int32 {
        let versions = SlotsAPI.supported.map(String.init)
        if json {
            Console.out("{\"current\":\(SlotsAPI.current),\"supported\":[\(versions.joined(separator: ","))]}")
        } else {
            Console.out(versions.joined(separator: "\n"))
        }
        return ExitCode.ok
    }
}
