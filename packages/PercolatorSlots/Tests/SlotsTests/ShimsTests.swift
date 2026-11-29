import Foundation
import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct ShimPlanTests {
    func xb(_ args: String...) -> ShimDecision { ShimPlan.decide(tool: .xcodebuild, arguments: args) }
    func sw(_ args: String...) -> ShimDecision { ShimPlan.decide(tool: .swift, arguments: args) }

    @Test(arguments: [
        "-showBuildSettings", "-showBuildSettingsForIndex", "-list", "-version", "-showsdks", "-showdestinations", "-showTestPlans",
        "-showComponent", "-checkFirstLaunchStatus", "-runFirstLaunch", "-license", "-usage", "-help", "-h", "-find-executable",
        "-find-library", "-exportArchive", "-exportNotarizedApp", "-importLocalizations", "-resolvePackageDependencies",
        "-create-xcframework", "-downloadPlatform", "-downloadAllPlatforms", "-downloadComponent", "-importPlatform", "-dry-run", "-n",
    ])
    func xcodebuildInfoFlagsPassThrough(flag: String) {
        #expect(xb(flag) == .passthrough)
        #expect(xb("-scheme", "App", "build", flag) == .passthrough)
    }

    @Test func xcodebuildActions() {
        #expect(xb("clean") == .passthrough)
        #expect(xb("clean", "installsrc") == .passthrough)
        #expect(xb("clean", "build") == .queue)
        #expect(xb("-scheme", "clean") == .queue)
        #expect(xb("-quiet", "clean") == .passthrough)
        #expect(xb() == .queue)
        #expect(xb("-scheme", "App") == .queue)
        #expect(xb("KEY=VALUE") == .queue)
        #expect(xb("KEY=VALUE", "clean") == .passthrough)
        #expect(xb("-scheme", "X", "clean") == .passthrough)
        #expect(xb("-exportLocalizations") == .queue)
        #expect(xb("frobnicate") == .queue)
        #expect(xb("test") == .queue)
        #expect(xb("-destination", "platform=macOS", "clean") == .passthrough)
    }

    @Test func xcodebuildEqualsFlagConsumesNothing() {
        #expect(xb("-configuration=Debug", "clean") == .passthrough)
    }

    @Test func xcodebuildFlagDoesNotConsumeDashValue() {
        #expect(xb("-scheme", "-quiet", "clean") == .passthrough)
    }

    @Test func xcodebuildColonFlagsAndSafetyNet() {
        #expect(xb("-scheme", "S", "clean", "-only-testing:Foo/Bar", "test") == .queue)
        #expect(xb("-only-testing:Foo", "test") == .queue)
        #expect(xb("-workspace", "X.xcworkspace", "-scheme", "Y", "-destination", "platform=macOS", "test") == .queue)
        #expect(xb("-project", "P.xcodeproj", "-list") == .passthrough)
        #expect(xb("-scheme", "build") == .queue)
        #expect(xb("-retry-tests-on-failure", "clean") == .passthrough)
        #expect(xb("-only-testing:Foo", "clean") == .passthrough)
    }

    @Test func xcrunDecidesByTheToolItRuns() {
        func run(_ args: String...) -> ShimDecision { ShimPlan.decide(tool: .xcrun, arguments: args) }
        #expect(run("xcodebuild", "-scheme", "A", "build") == .queue)
        #expect(run("swift", "test") == .queue)
        #expect(run("--sdk", "iphonesimulator", "xcodebuild", "test") == .queue)
        #expect(run("-sdk", "macosx", "--toolchain", "swift", "-r", "-l", "-v", "-n", "-k", "swift", "build") == .queue)
        #expect(run("--run", "--", "swift", "build") == .queue)
        #expect(run("/usr/bin/swift", "build") == .queue)
        #expect(run("xcodebuild", "-version") == .passthrough)
        #expect(run("xcodebuild", "clean") == .passthrough)
        #expect(run("swift", "package", "resolve") == .passthrough)
        #expect(run("simctl", "list") == .passthrough)
        #expect(run("--find", "swift", "build") == .passthrough)
        #expect(run("-f", "xcodebuild") == .passthrough)
        #expect(run("--show-sdk-path", "swift", "build") == .passthrough)
        #expect(run("--sdk", "swift") == .passthrough)
        #expect(run("--sdk") == .passthrough)
        #expect(run("--help", "swift", "build") == .passthrough)
        #expect(run("--version") == .passthrough)
        #expect(run() == .passthrough)
    }

    @Test func swiftDecisions() {
        #expect(sw("test", "--parallel", "--filter", "X") == .queue)
        #expect(sw("build", "-c", "release", "--product", "x") == .queue)
        #expect(sw("build") == .queue)
        #expect(sw("test") == .queue)
        #expect(sw("build", "--package-path", "x") == .queue)
        #expect(sw("run") == .passthrough)
        #expect(sw("package", "resolve") == .passthrough)
        #expect(sw() == .passthrough)
        #expect(sw("main.swift") == .passthrough)
        #expect(sw("--version") == .passthrough)
        #expect(sw("build", "--show-bin-path") == .passthrough)
        #expect(sw("test", "--show-codecov-path") == .passthrough)
        #expect(sw("test", "--show-coverage-path") == .passthrough)
        #expect(sw("test", "--help") == .passthrough)
        #expect(sw("build", "-h") == .passthrough)
        #expect(sw("build", "-help") == .passthrough)
        #expect(sw("build", "--version") == .passthrough)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShimScriptTests {
    @Test func xcodebuildScript() {
        let text = ShimScript.render(tool: .xcodebuild, xcslot: "/opt/bin/xcslot")
        #expect(text.hasPrefix("#!/bin/sh\n# xcslot-shim v1: queues heavy xcodebuild runs through xcslot."))
        #expect(text.contains("_xcslot='/opt/bin/xcslot'\n"))
        #expect(text.contains("exec \"$_xcslot\" shim xcodebuild -- \"$@\"; fi"))
        #expect(text.contains("_xcslot_candidate=\"${_xcslot_dir:-.}/xcodebuild\""))
        #expect(text.contains("! [ \"$_xcslot_candidate\" -ef \"$0\" ]"))
        #expect(text.contains("! /usr/bin/head -n 2 \"$_xcslot_candidate\" 2>/dev/null | /usr/bin/grep -q '^# xcslot-shim'"))
        #expect(!text.contains(" head ") && !text.contains(" grep "), "no PATH lookups in the fallback")
        #expect(text.contains("[ -x /usr/bin/xcodebuild ] && exec /usr/bin/xcodebuild \"$@\"\n"))
        #expect(text.contains("echo \"xcodebuild: not found (xcslot shim)\" >&2\nexit 127\n"))
    }

    @Test func swiftScriptOmitsXcodebuildFallback() {
        let text = ShimScript.render(tool: .swift, xcslot: "/x/xcslot")
        #expect(!text.contains("/usr/bin/xcodebuild"))
        #expect(text.contains("shim swift --"))
        #expect(text.contains("_xcslot_candidate=\"${_xcslot_dir:-.}/swift\""))
        #expect(text.contains("echo \"swift: not found (xcslot shim)\" >&2"))
    }

    @Test func xcrunScriptOnlyHandsBuildsAndSimctlBootedToXcslot() {
        let text = ShimScript.render(tool: .xcrun, xcslot: "/x/xcslot")
        #expect(text.hasPrefix("#!/bin/sh\n# xcslot-shim v1: queues heavy xcodebuild and swift runs behind xcrun (and aims simctl booted) through xcslot."))
        let dispatch = "xcodebuild:|swift:) if [ -x \"$_xcslot\" ] && \"$_xcslot\" shim-supports xcrun >/dev/null 2>&1; "
            + "then exec \"$_xcslot\" shim xcrun -- \"$@\"; fi ;;"
        #expect(text.contains(dispatch))
        #expect(text.contains("[ -x /usr/bin/xcrun ] && exec /usr/bin/xcrun \"$@\"\n"))
        #expect(text.contains("echo \"xcrun: not found (xcslot shim)\" >&2\nexit 127\n"))
        #expect(ShimScript.isShim(prefix: Data(text.utf8.prefix(256))))
    }

    /// #1011: `xcslot` itself on PATH beside the tools.
    @Test func theLauncherRunsXcslot() {
        let text = ShimScript.renderLauncher(xcslot: "/x/xcslot")
        #expect(text.hasPrefix("#!/bin/sh\n# xcslot-shim v1:"))
        #expect(text.contains("_xcslot='/x/xcslot'\nif [ -x \"$_xcslot\" ]; then exec \"$_xcslot\" \"$@\"; fi\n"))
        #expect(text.hasSuffix("echo \"xcslot: not found (xcslot shim: $_xcslot is gone)\" >&2\nexit 127\n"))
        #expect(ShimScript.isShim(prefix: Data(text.utf8.prefix(256))))
    }

    /// #1011: a shim names its installer's store unless the caller names one; only the store's variables.
    @Test(arguments: ShimTool.allCases.map(Optional.some) + [nil])
    func storeDefaultsComeBeforeAnyExec(tool: ShimTool?) throws {
        let defaults = ["XCSLOT_HOME": "/Users/o'neil/.percolator/xcslot", "XCSLOT_SIM_PREFIX": "ptr-", "PATH": "/evil"]
        let text = tool.map { ShimScript.render(tool: $0, xcslot: "/x/xcslot", defaults: defaults) }
            ?? ShimScript.renderLauncher(xcslot: "/x/xcslot", defaults: defaults)
        let home = #"if [ -z "${XCSLOT_HOME:-}" ]; then XCSLOT_HOME='/Users/o'\''neil/.percolator/xcslot'; export XCSLOT_HOME; fi"#
        let prefix = #"if [ -z "${XCSLOT_SIM_PREFIX:-}" ]; then XCSLOT_SIM_PREFIX='ptr-'; export XCSLOT_SIM_PREFIX; fi"#
        let at = try #require(text.range(of: home))
        #expect(text.contains(prefix))
        #expect(!text.contains("/evil"))
        #expect(at.lowerBound < (text.range(of: "exec ")?.lowerBound ?? text.endIndex))
    }

    /// The defaults as `sh` runs them: set when unset or empty, never over the caller's.
    @Test(arguments: [(nil, "/store"), ("", "/store"), ("/mine", "/mine")] as [(String?, String)])
    func theStoreDefaultYieldsToTheCaller(inherited: String?, expected: String) async throws {
        let script = ShimScript.renderLauncher(xcslot: "/usr/bin/printenv", defaults: ["XCSLOT_HOME": "/store"])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", "XCSLOT_HOME"]
        process.environment = inherited.map { ["XCSLOT_HOME": $0] } ?? [:]
        let output = FileManager.default.temporaryDirectory.appending(path: "shim-defaults-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        process.standardOutput = try FileHandle(forWritingTo: output)
        // Suspends (never `waitUntilExit`: it blocks a pool thread and ignores the time limit).
        let (exited, continuation) = AsyncStream<Never>.makeStream()
        process.terminationHandler = { _ in continuation.finish() }
        try process.run()
        for await _ in exited {}
        if process.isRunning {
            process.terminate()
            throw CancellationError()
        }
        #expect(try String(contentsOf: output, encoding: .utf8) == expected + "\n")
    }

    @Test func pathIsQuotedForSh() {
        let text = ShimScript.render(tool: .swift, xcslot: "/Users/o'neil/My Apps/xcslot")
        #expect(text.contains("_xcslot='/Users/o'\\''neil/My Apps/xcslot'\n"))
    }

    @Test func isShimRules() {
        #expect(ShimScript.isShim(prefix: Data(ShimScript.render(tool: .swift, xcslot: "/x").utf8.prefix(256))))
        #expect(!ShimScript.isShim(prefix: Data([0xCF, 0xFA, 0xED, 0xFE, 0x00, 0x0A, 0xFF])))
        #expect(!ShimScript.isShim(prefix: Data()))
        #expect(!ShimScript.isShim(prefix: Data("# xcslot-shim\nrest\n".utf8)))
        #expect(!ShimScript.isShim(prefix: Data("a\nb\n# xcslot-shim\n".utf8)))
        #expect(ShimScript.isShim(prefix: Data("#!/bin/sh\n# xcslot-shim".utf8)))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShimResolverTests {
    func resolve(_ tool: ShimTool, _ path: String?, executable: Set<String>, shims: Set<String> = []) -> String? {
        ShimResolver.resolve(tool: tool, path: path, isExecutableFile: { executable.contains($0) }, isShim: { shims.contains($0) })
    }

    func resolve(_ path: String?, executable: Set<String>, shims: Set<String> = []) -> String? {
        resolve(.xcodebuild, path, executable: executable, shims: shims)
    }

    @Test func skipsShimEntries() {
        let found = resolve(
            "/shims:/real", executable: ["/shims/xcodebuild", "/real/xcodebuild"], shims: ["/shims/xcodebuild"])
        #expect(found == "/real/xcodebuild")
    }

    @Test func emptyEntryIsCurrentDirectory() {
        #expect(resolve(.swift, "/a::/b", executable: ["./swift"]) == "./swift")
        #expect(resolve(.swift, ":/b", executable: ["./swift"]) == "./swift")
    }

    @Test func twoShimDirsThenReal() {
        let found = resolve(
            "/s1:/s2:/real", executable: ["/s1/xcodebuild", "/s2/xcodebuild", "/real/xcodebuild"],
            shims: ["/s1/xcodebuild", "/s2/xcodebuild"])
        #expect(found == "/real/xcodebuild")
    }

    @Test func nothingFound() {
        #expect(resolve(.swift, "/a:/b", executable: []) == nil)
        #expect(resolve(.swift, nil, executable: ["/usr/bin/swift"]) == nil)
        #expect(resolve(.xcodebuild, "/a", executable: []) == nil)
    }

    @Test func xcodebuildFallback() {
        #expect(resolve("/a", executable: ["/usr/bin/xcodebuild"]) == "/usr/bin/xcodebuild")
        #expect(resolve(nil, executable: ["/usr/bin/xcodebuild"]) == "/usr/bin/xcodebuild")
    }

    @Test func xcrunFallback() {
        #expect(resolve(.xcrun, "/a", executable: ["/usr/bin/xcrun"]) == "/usr/bin/xcrun")
        #expect(resolve(.xcrun, "/s:/real", executable: ["/s/xcrun", "/real/xcrun"], shims: ["/s/xcrun"]) == "/real/xcrun")
    }

    @Test func fallbackThatIsAShimIsNil() {
        #expect(resolve("/a", executable: ["/usr/bin/xcodebuild"], shims: ["/usr/bin/xcodebuild"]) == nil)
    }

    @Test func nonExecutableSkipped() {
        #expect(resolve(.swift, "/a:/b", executable: ["/b/swift"]) == "/b/swift")
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShimDirectoryTests {
    @Test func rules() {
        #expect(ShimDirectory.user(environment: ["XCSLOT_SHIMS_DIR": "/tmp/s", "HOME": "/h"]).path == "/tmp/s")
        #expect(ShimDirectory.user(environment: ["HOME": "/h"]).path == "/h/.local/share/xcslot/shims")
        #expect(ShimDirectory.user(environment: [:]).path == NSHomeDirectory() + "/.local/share/xcslot/shims")
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShimInstallerTests {
    func tempDir() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("shims-\(UUID().uuidString)")
        return url
    }

    func read(_ dir: URL, _ tool: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(tool), encoding: .utf8) }

    @Test func freshInstallThenIdempotent() throws {
        let dir = try tempDir().appendingPathComponent("a/b")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent()) }
        let first = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        let names = ShimTool.allCases.map(\.rawValue) + [ShimScript.launcher]
        #expect(first.map(\.name) == names)
        #expect(first.allSatisfy { $0.change == .written })
        #expect(first.map(\.path) == names.map { dir.appendingPathComponent($0).path })
        #expect(read(dir, "xcslot") == ShimScript.renderLauncher(xcslot: "/x/xcslot"))
        #expect(read(dir, "swift") == ShimScript.render(tool: .swift, xcslot: "/x/xcslot"))
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("swift").path)
        #expect((attrs[.posixPermissions] as? Int) == 0o755)
        let second = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        #expect(second.allSatisfy { $0.change == .unchanged })
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(files == ["swift", "xcodebuild", "xcrun", "xcslot"])
    }

    @Test func rewritesWhenPathChanges() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        let again = try ShimInstaller.install(into: dir, xcslot: "/y/xcslot")
        #expect(again.allSatisfy { $0.change == .written })
        #expect(read(dir, "xcodebuild") == ShimScript.render(tool: .xcodebuild, xcslot: "/y/xcslot"))
    }

    @Test func foreignFileRefusesAndWritesNothing() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "#!/bin/sh\necho mine\n".write(to: dir.appendingPathComponent("xcodebuild"), atomically: true, encoding: .utf8)
        let foreign = dir.appendingPathComponent("xcodebuild").path
        #expect(throws: ShimInstallError.foreignFile(path: foreign)) {
            try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        }
        #expect(read(dir, "xcodebuild") == "#!/bin/sh\necho mine\n")
        #expect(read(dir, "swift") == nil)
    }

    /// A foreign `xcslot` (someone's own binary there) never costs the tools: the launcher is skipped and kept out of
    /// both lists.
    @Test func aForeignXcslotIsLeftAndTheToolsInstalled() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "binary".write(to: dir.appendingPathComponent("xcslot"), atomically: true, encoding: .utf8)
        let outcomes = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        #expect(outcomes.map(\.name) == ShimTool.allCases.map(\.rawValue))
        #expect(read(dir, "xcslot") == "binary")
        #expect(try ShimInstaller.uninstall(from: dir).count == ShimTool.allCases.count)
        #expect(read(dir, "xcslot") == "binary")
    }

    @Test func directoryAtToolPathRefuses() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let swiftPath = dir.appendingPathComponent("swift")
        try FileManager.default.createDirectory(at: swiftPath, withIntermediateDirectories: true)
        #expect(throws: ShimInstallError.foreignFile(path: swiftPath.path)) {
            try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        }
        #expect(read(dir, "xcodebuild") == nil)
    }

    @Test func uninstallRemovesShimsAndEmptyDirectory() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        let removed = try ShimInstaller.uninstall(from: dir)
        #expect(Set(removed) == Set((ShimTool.allCases.map(\.rawValue) + ["xcslot"]).map { dir.appendingPathComponent($0).path }))
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func uninstallLeavesForeignFileAndDirectory() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("swift"))
        try "mine\n".write(to: dir.appendingPathComponent("swift"), atomically: true, encoding: .utf8)
        let removed = try ShimInstaller.uninstall(from: dir)
        #expect(removed == ["xcodebuild", "xcrun", "xcslot"].map { dir.appendingPathComponent($0).path })
        #expect(read(dir, "swift") == "mine\n")
        #expect(FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func nonExecutableShimIsFixed() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        let path = dir.appendingPathComponent("swift").path
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        let outcomes = try ShimInstaller.install(into: dir, xcslot: "/x/xcslot")
        #expect(outcomes.first { $0.name == "swift" }?.change == .written)
        #expect(outcomes.first { $0.name == "xcodebuild" }?.change == .unchanged)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? Int) == 0o755)
    }

    @Test func symlinkAtToolPathRefused() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("real-target")
        try ShimScript.render(tool: .swift, xcslot: "/x/xcslot").write(to: target, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("swift")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: ShimInstallError.foreignFile(path: link.path)) {
            try ShimInstaller.install(into: dir, xcslot: "/y/xcslot")
        }
        #expect(read(dir, "real-target") == ShimScript.render(tool: .swift, xcslot: "/x/xcslot"))
        #expect(read(dir, "xcodebuild") == nil)
    }

    @Test func uninstallRegularFileInsteadOfDirectory() throws {
        let file = try tempDir()
        defer { try? FileManager.default.removeItem(at: file) }
        try "x".write(to: file, atomically: true, encoding: .utf8)
        #expect(try ShimInstaller.uninstall(from: file) == [])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func uninstallMissingDirectory() throws {
        let dir = try tempDir()
        #expect(try ShimInstaller.uninstall(from: dir) == [])
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShimCLIParseTests {
    func parse(_ args: [String]) throws(UsageError) -> CLICommand { try CLIParse.parse(args, environment: [:]) }

    @Test func shimParse() throws {
        #expect(try parse(["shim", "xcodebuild", "--", "-scheme", "A", "build"]) == .shim(tool: .xcodebuild, arguments: ["-scheme", "A", "build"]))
        #expect(try parse(["shim", "swift", "--"]) == .shim(tool: .swift, arguments: []))
        #expect(try parse(["shim", "swift", "--", "--", "x"]) == .shim(tool: .swift, arguments: ["--", "x"]))
    }

    @Test func shimErrors() {
        #expect(throws: UsageError.self) { try parse(["shim", "swift", "build"]) }
        #expect(throws: UsageError.self) { try parse(["shim", "swift"]) }
        #expect(throws: UsageError.self) { try parse(["shim"]) }
        #expect(throws: UsageError("shim: unknown tool 'make' (xcodebuild, swift or xcrun)")) { try parse(["shim", "make", "--", "x"]) }
    }

    @Test func shimSupportsParse() throws {
        #expect(try parse(["shim-supports", "xcrun"]) == .shimSupports(.xcrun))
        #expect(throws: UsageError.self) { try parse(["shim-supports"]) }
        #expect(throws: UsageError.self) { try parse(["shim-supports", "make"]) }
        #expect(throws: UsageError.self) { try parse(["shim-supports", "xcrun", "x"]) }
    }

    @Test func shimsVerbs() throws {
        #expect(try parse(["shims", "install"]) == .shimsInstall(directory: nil, json: false, api: nil))
        #expect(try parse(["shims", "uninstall"]) == .shimsUninstall(directory: nil, json: false, api: nil))
        #expect(try parse(["shims", "status"]) == .shimsStatus(directory: nil, json: false, api: nil))
        #expect(try parse(["shims", "path"]) == .shimsPath)
        #expect(try parse(["shims", "install", "/d", "--json"]) == .shimsInstall(directory: "/d", json: true, api: nil))
        #expect(try parse(["shims", "uninstall", "--json", "--api", "1", "/d"]) == .shimsUninstall(directory: "/d", json: true, api: 1))
        #expect(try parse(["shims", "status", "--json"]) == .shimsStatus(directory: nil, json: true, api: nil))
    }

    @Test func shimsErrors() {
        #expect(throws: UsageError.self) { try parse(["shims"]) }
        #expect(throws: UsageError.self) { try parse(["shims", "bogus"]) }
        #expect(throws: UsageError.self) { try parse(["shims", "install", "--dir", "x"]) }
        #expect(throws: UsageError.self) { try parse(["shims", "path", "extra"]) }
        for bad in [["install", "/a", "/b"], ["install", ""], ["install", "--api", "1"], ["status", "--json", "--api", "x"]] {
            #expect(throws: UsageError.self, Comment(rawValue: bad.joined(separator: " "))) { try parse(["shims"] + bad) }
        }
    }

    @Test func usageMentionsShims() {
        #expect(CLIParse.usage.contains("xcslot shims install|uninstall|status [<dir>]"))
    }

    @Test func shimRunOptionsMaxWait() {
        func options(_ command: [String], _ environment: [String: String] = [:]) -> RunOptions {
            CLIParse.shimRunOptions(command: command, environment: environment, directory: "/w", root: "/w")
        }
        let base = options(["/x/swift", "build"])
        #expect(
            base == RunOptions(
                pool: "xcode", weight: 1, autoWeight: true, label: "swift build", maxWait: .seconds(3600), maxRun: .seconds(3600),
                maxIdle: .seconds(600), command: ["/x/swift", "build"]
            )
        )
        let honoured = options(["c"], ["XCSLOT_MAX_WAIT": "5m"])
        #expect(honoured.maxWait == .seconds(300))
        #expect(honoured.ignoredMaxWait == nil)
        let bad = options(["c"], ["XCSLOT_MAX_WAIT": "soon"])
        #expect(bad.maxWait == .seconds(3600))
        #expect(bad.ignoredMaxWait == "soon")
    }
}
