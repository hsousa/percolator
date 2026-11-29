import Darwin
import Foundation
import MachO
import Slots
import SlotsClient

/// `xcslot shims install|uninstall|status|path`: manage a shim directory (the user's unless one is named). `--json`
/// prints one `api: 1` document (or `kind: error`, exit 1) on stdout and nothing else there.
enum ShimsCommand {
    static func install(directory: String?, json: Bool, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let directory = resolve(directory, environment: environment)
        guard let executable = runningExecutable() else {
            return fail(SlotsQueueError(code: .failed, message: "cannot determine the path of the running executable"), json: json)
        }
        if executable.contains("/.build/") {
            Console.error(
                "xcslot: warning: shims will point at a build directory (\(executable)); install from a stable copy (Percolator's Settings, or a release build)"
            )
        }
        // #1011: the store this install runs with (a Percolator daemon's home) becomes the shims' default, so runs
        // through user shims queue with that home's runs.
        let defaults = environment.filter { ShimScript.storeVariables.contains($0.key) && !$0.value.isEmpty }
        switch ShimsAPI.install(into: directory, xcslot: executable, defaults: defaults) {
        case .failure(let error): return fail(error, json: json)
        case .success(let document):
            if json { return print(document) }
            for shim in document.shims {
                Console.out("\(shim.change == SlotsShims.Shim.written ? "wrote" : "unchanged") \(shim.path)")
            }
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

    static func uninstall(directory: String?, json: Bool, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let directory = resolve(directory, environment: environment)
        switch ShimsAPI.uninstall(from: directory) {
        case .failure(let error): return fail(error, json: json)
        case .success(let document):
            if json { return print(document) }
            if document.removed.isEmpty { Console.out("no shims in \(directory.path)") }
            for path in document.removed { Console.out("removed \(path)") }
            return ExitCode.ok
        }
    }

    static func status(directory: String?, json: Bool, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let document = ShimsAPI.status(of: resolve(directory, environment: environment))
        if json { return print(document) }
        Console.out("\(document.installed ? "installed" : "not installed") in \(document.directory)")
        return ExitCode.ok
    }

    private static func resolve(_ named: String?, environment: [String: String]) -> URL {
        named.map { URL(fileURLWithPath: $0) } ?? ShimDirectory.user(environment: environment)
    }

    private static func print(_ document: some Encodable) -> Int32 {
        guard let line = try? SlotsAPI.line(document) else { return ExitCode.failure }
        Console.out(line)
        return ExitCode.ok
    }

    private static func fail(_ error: SlotsQueueError, json: Bool) -> Int32 {
        if json { _ = print(error) } else { Console.error("xcslot: \(error.message)") }
        return ExitCode.failure
    }

    static func path(environment: [String: String]) -> Int32 {
        Console.out(ShimDirectory.user(environment: environment).path)
        return ExitCode.ok
    }

    /// `realpath` of the running executable.
    static func runningExecutable() -> String? {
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
