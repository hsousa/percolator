import Darwin

/// Asks the kernel's sandbox (Seatbelt) what another process may do: `sandbox_check` from libsystem_sandbox (private,
/// no header; looked up once with dlsym). Used by the real browser host tests (#343) to prove the CEF helpers are
/// sandboxed. Measured (macOS 27): a WebKit WebContent pid → `isSandboxed` true, `mayRead(~/.zshrc)` false,
/// `mayRead(/System/Library/CoreServices/SystemVersion.plist)` true; launchd (pid 1) → unsandboxed, reads both.
enum SandboxCheck {
    /// `sandbox_check(pid, operation, type, ...)` is variadic. On arm64 Darwin variadic arguments go on the stack, never
    /// in registers, so the path is passed as the 9th argument (x0…x7 full: the 5 padding words fill x3…x7).
    private typealias PathCheck = @convention(c) (pid_t, UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int,
                                                   UnsafePointer<CChar>) -> Int32
    private typealias AnyCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
    /// `SANDBOX_FILTER_NONE`, `SANDBOX_FILTER_PATH`, `SANDBOX_CHECK_NO_REPORT` (a denied probe logs no violation).
    private static let filterNone: Int32 = 0
    private static let filterPath: Int32 = 1
    private static let noReport: Int32 = 0x4000_0000

    /// The function's address (Sendable as a bit pattern), nil when libsystem_sandbox lacks it.
    private static let address: UInt? = {
        guard let handle = dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW | RTLD_NOLOAD) ?? dlopen(nil, RTLD_NOW),
              let symbol = dlsym(handle, "sandbox_check") else { return nil }
        return UInt(bitPattern: symbol)
    }()

    private static var symbol: UnsafeMutableRawPointer? { address.flatMap { UnsafeMutableRawPointer(bitPattern: $0) } }

    /// True when `pid` runs under any sandbox profile; nil when the call is unavailable or failed (e.g. no such pid).
    static func isSandboxed(_ pid: pid_t) -> Bool? {
        guard let symbol else { return nil }
        let check = unsafeBitCast(symbol, to: AnyCheck.self)
        let result = check(pid, nil, filterNone | noReport)
        return result < 0 ? nil : result != 0
    }

    /// True when `pid`'s sandbox allows `file-read-data` on `path` (also for an unsandboxed pid); nil when unavailable.
    static func mayRead(_ pid: pid_t, _ path: String) -> Bool? {
        #if arch(arm64)
        guard let symbol else { return nil }
        let check = unsafeBitCast(symbol, to: PathCheck.self)
        let result = check(pid, "file-read-data", filterPath | noReport, 0, 0, 0, 0, 0, path)
        return result < 0 ? nil : result == 0
        #else
        return nil
        #endif
    }
}
