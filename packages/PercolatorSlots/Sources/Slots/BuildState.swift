import CryptoKit
import Foundation

/// Cold-run detection (#751): a run whose build folder holds no build yet (fresh worktree, first use of a scratch path,
/// first Release or simulator build) costs several times a warm one, so it gets its own `WeightSuggestion.Key`. The
/// folder comes from the command (`probe`; never `xcodebuild -showBuildSettings`: 4-7 s per run) or from
/// `XCSLOT_BUILD_DIR` for a wrapped script; `isCold` is a few `stat`s. nil probe = unknown, never blocks a run.
public enum BuildState {
    /// A wrapped script's build folder (SwiftPM scratch path or DerivedData); wins over the command. Consumed: `xcslot`
    /// strips it from the child's environment.
    public static let folderVariable = "XCSLOT_BUILD_DIR"

    public enum Probe: Sendable, Equatable {
        /// `swift build|test|run`'s scratch path.
        case swiftPM(scratch: String)
        /// `xcodebuild`'s DerivedData folder; `products` = `<Configuration>[-<platform>]` under `Build/Products` when both
        /// are known from the arguments.
        case xcode(derivedData: String, products: String?)
        /// `XCSLOT_BUILD_DIR`: either kind, configuration unknown.
        case folder(String)
    }

    static let swiftBuildDatabase = "out/Intermediates.noindex/XCBuildData/build.db"
    static let nativeBuildDatabase = "build.db"
    static let xcodeBuildDatabase = "Build/Intermediates.noindex/XCBuildData/build.db"

    /// Xcode's DerivedData folder suffix for a workspace/project path: MD5 of the path, each 8-byte half a big-endian
    /// integer written as 14 base-26 letters (most significant first). Undocumented but stable for a decade;
    /// `scripts/tests/test-xcslot-cold.sh` checks it against `-showBuildSettings`.
    public static func derivedDataHash(_ path: String) -> String {
        let digest = Array(Insecure.MD5.hash(data: Data(path.utf8)))
        func letters(_ bytes: ArraySlice<UInt8>) -> String {
            var value = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var out = [Character](repeating: "a", count: 14)
            for index in out.indices.reversed() {
                out[index] = Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(value % 26)))
                value /= 26
            }
            return String(out)
        }
        return letters(digest[0..<8]) + letters(digest[8..<16])
    }

    /// The build folder `command` (argv) uses, run from `cwd`; `derivedDataRoot` = Xcode's DerivedData root;
    /// `listDirectory` = entry names (to find the one project in `cwd`). nil = not a build command we can read.
    public static func probe(
        command: [String], environment: [String: String], cwd: String, derivedDataRoot: String, listDirectory: (String) -> [String]
    ) -> Probe? {
        if let folder = environment[folderVariable], !folder.isEmpty { return .folder(absolute(folder, from: cwd)) }
        guard let tool = command.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) else { return nil }
        let args = Array(command.dropFirst())
        switch tool {
        case "swift": return swiftProbe(args, cwd: cwd)
        case "xcodebuild": return xcodeProbe(args, cwd: cwd, derivedDataRoot: derivedDataRoot, listDirectory: listDirectory)
        default: return nil
        }
    }

    /// No build database (and, for a known configuration/platform, no products folder) = cold.
    public static func isCold(_ probe: Probe) -> Bool {
        func exists(_ base: String, _ relative: String) -> Bool { FileManager.default.fileExists(atPath: base + "/" + relative) }
        switch probe {
        case .swiftPM(let scratch):
            return !exists(scratch, swiftBuildDatabase) && !exists(scratch, nativeBuildDatabase)
        case .xcode(let derivedData, let products):
            guard exists(derivedData, xcodeBuildDatabase) else { return true }
            return products.map { !exists(derivedData, "Build/Products/" + $0) } ?? false
        case .folder(let folder):
            return ![swiftBuildDatabase, nativeBuildDatabase, xcodeBuildDatabase].contains { exists(folder, $0) }
        }
    }

    /// The folder `command` builds in, one run at a time (#815: a second xcodebuild on a DerivedData folder fails "database
    /// is locked"; SwiftPM waits on its `.build` lock holding an idle slot): `probe`'s folder, `resolved`. nil for an
    /// `xcodebuild` with an info flag (`-showBuildSettings`, `-list`, …) or whose only heavy action is
    /// `test-without-building` (reads built products, never the build database).
    public static func exclusiveFolder(command: [String], probe: Probe?) -> String? {
        let folder: String
        switch probe {
        case nil: return nil
        case .swiftPM(let scratch)?: folder = scratch
        case .folder(let path)?: folder = path
        case .xcode(let derivedData, _)?:
            let arguments = Set(command.dropFirst())
            guard arguments.isDisjoint(with: ShimPlan.xcodebuildInfoFlags),
                  arguments.intersection(ShimPlan.heavyActions) != ["test-without-building"] else { return nil }
            folder = derivedData
        }
        let path = resolved(folder)
        return path.isEmpty ? nil : path
    }

    /// `path` standardized, with its deepest existing ancestor `realpath`'d (symlinks and the stored case resolved), the
    /// missing rest (a cold build's folder) appended: two spellings of one folder give one key.
    static func resolved(_ path: String) -> String {
        var head = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        while head.count > 1 {
            if let real = realpath(head, nil) {
                defer { free(real) }
                let base = String(cString: real)
                return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    /// `probe` on the real filesystem (`cwd`'s entries listed); nil = unknown.
    public static func probe(command: [String], environment: [String: String], cwd: String, derivedDataRoot: String) -> Probe? {
        probe(command: command, environment: environment, cwd: cwd, derivedDataRoot: derivedDataRoot) {
            (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []
        }
    }

    /// `swift build|test|run [--package-path P | -C P] [--scratch-path S]`; arguments after `--` are the tool's.
    static func swiftProbe(_ args: [String], cwd: String) -> Probe? {
        guard let subcommand = args.first, ["build", "test", "run"].contains(subcommand) else { return nil }
        var package: String?, scratch: String?
        var cursor = Array(args.dropFirst())[...]
        while let arg = cursor.popFirst(), arg != "--" {
            let (name, inline) = split(arg)
            switch name {
            case "--package-path", "-C", "--chdir": package = inline ?? cursor.popFirst()
            case "--scratch-path", "--build-path": scratch = inline ?? cursor.popFirst()
            default: break
            }
        }
        // A relative scratch path is from the cwd (SwiftPM resolves it there), not from the package.
        if let scratch { return .swiftPM(scratch: absolute(scratch, from: cwd)) }
        return .swiftPM(scratch: absolute(package ?? ".", from: cwd) + "/.build")
    }

    /// `xcodebuild`: the last `-derivedDataPath`, else `<root>/<Name>-<hash>` of `-workspace`/`-project` (else the one
    /// `.xcodeproj` in `cwd` when there's no workspace beside it).
    static func xcodeProbe(_ args: [String], cwd: String, derivedDataRoot: String, listDirectory: (String) -> [String]) -> Probe? {
        var derived: String?, container: String?, configuration: String?, sdk: String?, destination: String?
        var cursor = args[...]
        while let arg = cursor.popFirst() {
            switch arg {
            case "-derivedDataPath": derived = cursor.popFirst()
            case "-workspace", "-project": container = cursor.popFirst()
            case "-configuration": configuration = cursor.popFirst()
            case "-sdk": sdk = cursor.popFirst()
            case "-destination": destination = destination ?? cursor.popFirst()
            default: break
            }
        }
        let products = configuration.flatMap { config in platformSuffix(sdk: sdk, destination: destination).map { config + $0 } }
        if let derived { return .xcode(derivedData: absolute(derived, from: cwd), products: products) }
        if container == nil {
            let entries = listDirectory(cwd)
            let projects = entries.filter { $0.hasSuffix(".xcodeproj") }
            guard projects.count == 1, !entries.contains(where: { $0.hasSuffix(".xcworkspace") }) else { return nil }
            container = projects[0]
        }
        guard let container else { return nil }
        let path = absolute(container, from: cwd)
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return .xcode(derivedData: "\(derivedDataRoot)/\(name)-\(derivedDataHash(path))", products: products)
    }

    /// `""` (macOS), `-iphonesimulator`, …; nil = unknown (no `-sdk`/`-destination`, only an `id=`, an unknown platform).
    /// `-sdk` wins over `-destination`.
    static func platformSuffix(sdk: String?, destination: String?) -> String? {
        if let sdk {
            let name = String(sdk.prefix { !$0.isNumber && $0 != "." })
            return name == "macosx" ? "" : "-" + name
        }
        guard let destination else { return nil }
        var fields: [String: String] = [:]
        for pair in destination.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            fields[parts[0] == "generic/platform" ? "platform" : parts[0]] = parts[1]
        }
        guard let platform = fields["platform"] else { return nil }
        if platform == "macOS" { return fields["variant"] == "Mac Catalyst" ? "-maccatalyst" : "" }
        let simulator = platform.hasSuffix(" Simulator")
        let base = simulator ? String(platform.dropLast(" Simulator".count)) : platform
        let sdks = ["iOS": ("iphoneos", "iphonesimulator"), "tvOS": ("appletvos", "appletvsimulator"),
                    "watchOS": ("watchos", "watchsimulator"), "visionOS": ("xros", "xrsimulator")]
        guard let pair = sdks[base] else { return nil }
        return "-" + (simulator ? pair.1 : pair.0)
    }

    /// `--name=value` → (name, value); else (arg, nil).
    static func split(_ arg: String) -> (String, String?) {
        guard arg.hasPrefix("--"), let equals = arg.firstIndex(of: "=") else { return (arg, nil) }
        return (String(arg[..<equals]), String(arg[arg.index(after: equals)...]))
    }

    /// `path` against `cwd`, `.`/`..` resolved, symlinks kept (Xcode hashes the path as given), no trailing slash.
    static func absolute(_ path: String, from cwd: String) -> String {
        URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path
    }
}
