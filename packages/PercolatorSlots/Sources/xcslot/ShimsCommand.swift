import Darwin
import Foundation
import MachO
import Slots

/// `xcslot shims install|uninstall|path`: manage the user's shim directory.
enum ShimsCommand {
    static func install(environment: [String: String]) -> Int32 {
        let directory = ShimDirectory.user(environment: environment)
        guard let executable = runningExecutable() else {
            Console.error("xcslot: cannot determine the path of the running executable")
            return ExitCode.failure
        }
        if executable.contains("/.build/") {
            Console.error(
                "xcslot: warning: shims will point at a build directory (\(executable)); run scripts/install-xcslot.sh for a stable copy"
            )
        }
        do {
            for outcome in try ShimInstaller.install(into: directory, xcslot: executable) {
                Console.out("\(outcome.change == .written ? "wrote" : "unchanged") \(outcome.path)")
            }
        } catch ShimInstallError.foreignFile(let path) {
            Console.error("xcslot: \(path) exists and is not an xcslot shim; not touching it")
            return ExitCode.failure
        } catch {
            Console.error("xcslot: cannot install shims into \(directory.path): \(error.localizedDescription)")
            return ExitCode.failure
        }
        Console.out(
            """
            Put \(directory.path) first on PATH in both ~/.zshenv (non-login shells: agents, scripts) and ~/.zprofile \
            (login shells: macOS path_helper in /etc/zprofile moves /usr/bin ahead of entries set in ~/.zshenv):
              export PATH="\(directory.path):$PATH"
            Percolator agents get their own shims without this.
            """
        )
        return ExitCode.ok
    }

    static func uninstall(environment: [String: String]) -> Int32 {
        let directory = ShimDirectory.user(environment: environment)
        do {
            let removed = try ShimInstaller.uninstall(from: directory)
            if removed.isEmpty { Console.out("no shims in \(directory.path)") }
            for path in removed { Console.out("removed \(path)") }
            return ExitCode.ok
        } catch {
            Console.error("xcslot: cannot remove shims from \(directory.path): \(error.localizedDescription)")
            return ExitCode.failure
        }
    }

    static func path(environment: [String: String]) -> Int32 {
        Console.out(ShimDirectory.user(environment: environment).path)
        return ExitCode.ok
    }

    /// `realpath` of the running executable.
    private static func runningExecutable() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        guard let raw = buffer.withUnsafeBufferPointer({ $0.baseAddress.map { String(cString: $0) } }) else { return nil }
        guard let resolved = realpath(raw, nil) else { return raw }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
