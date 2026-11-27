import Darwin
import Foundation
import Slots

/// What `vm test` reads from this Mac: the tools, whether a VM run is possible (`VMAvailability`) and the checkout.
enum VMHost {
    /// A `tart list`, `xcodebuild -version` or `git` call that takes longer is stuck.
    static let queryTimeout = 120

    struct Tools {
        var tart: String
        var xcodebuild: String
        var image: String
        var xcodeBuild: String
    }

    struct Unavailable: Error {
        var why: String
        /// `VMAvailability.needsSetup`.
        var needsSetup = false
    }

    static func probe(_ environment: [String: String]) -> Result<Tools, Unavailable> {
        let tart = tartPath(environment)
        // Past our own shims: the engine queues what needs queueing itself.
        let xcodebuild = ShimResolver.resolve(
            tool: .xcodebuild, path: environment["PATH"], isExecutableFile: ShimCommand.isExecutableFile, isShim: ShimCommand.isShim
        )
        let version = xcodebuild.flatMap { output($0, ["-version"]) }
        let list = tart.flatMap { output($0, ["list"]) }
        switch VMAvailability.decide(tart: tart, xcodeVersion: version, tartList: list) {
        case .unavailable(let why):
            let needsSetup = VMAvailability.needsSetup(tart: tart, xcodeVersion: version, tartList: list)
            return .failure(Unavailable(why: why, needsSetup: needsSetup))
        case .available(let image, let build):
            guard let tart, let xcodebuild else { return .failure(Unavailable(why: "tart or xcodebuild not found")) }
            return .success(Tools(tart: tart, xcodebuild: xcodebuild, image: image, xcodeBuild: build))
        }
    }

    /// `XCSLOT_TART`, else the first `tart` on PATH.
    static func tartPath(_ environment: [String: String]) -> String? {
        if let named = environment["XCSLOT_TART"], !named.isEmpty { return ShimCommand.isExecutableFile(named) ? named : nil }
        return (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/tart" }.first(where: ShimCommand.isExecutableFile)
    }

    /// stdout of a successful run, else nil.
    static func output(_ executable: String, _ arguments: [String]) -> String? {
        let result = SimCommand.run(executable, arguments, timeout: queryTimeout)
        return result.launchError == nil && result.status == 0 ? String(decoding: result.stdout, as: UTF8.self) : nil
    }

    /// The git checkout holding `directory`, else the `-project`/`-workspace`'s folder, else `directory`. Canonical.
    static func checkout(directory: URL, arguments: [String]) -> (root: String, git: Bool) {
        if let top = output("/usr/bin/git", ["-C", directory.path, "rev-parse", "--show-toplevel"])?.trimmingCharacters(in: .newlines),
           !top.isEmpty {
            return (canonical(top), true)
        }
        let container = VMPlan.value(of: "-project", in: arguments) ?? VMPlan.value(of: "-workspace", in: arguments)
        let root = container.map { URL(fileURLWithPath: absolute($0, in: directory)).deletingLastPathComponent().path } ?? directory.path
        return (canonical(root), false)
    }

    static func absolute(_ path: String, in directory: URL) -> String {
        URL(fileURLWithPath: path, relativeTo: directory).standardizedFileURL.path
    }

    /// `realpath`, or the path as given when it doesn't resolve.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
