import Foundation
@testable import Slots
import Testing

/// Cold-run detection (#751): which build folder a command uses (`BuildState.probe`) and whether it holds a build yet
/// (`BuildState.isCold`). Folder checks run on a temp dir.
@Suite(.timeLimit(.minutes(1)))
struct BuildStateTests {
    let cwd = "/work/repo"
    let root = "/dd"

    func probe(_ command: [String], env: [String: String] = [:], entries: [String] = []) -> BuildState.Probe? {
        BuildState.probe(command: command, environment: env, cwd: cwd, derivedDataRoot: root) { path in
            path == "/work/repo" ? entries : []
        }
    }

    func xcode(_ project: String, products: String? = nil) -> BuildState.Probe {
        let name = URL(fileURLWithPath: project).deletingPathExtension().lastPathComponent
        return .xcode(derivedData: "\(root)/\(name)-\(BuildState.derivedDataHash(project))", products: products)
    }

    // MARK: Xcode's DerivedData folder name

    /// Matches `xcodebuild -showBuildSettings` OBJROOT for that path (`scripts/tests/test-xcslot-cold.sh` checks it live).
    @Test func derivedDataHashMatchesXcode() {
        #expect(
            BuildState.derivedDataHash("/Users/hsousa/Code/personal/percolator/.claude/worktrees/ptr-3/apps/mac/Percolator.xcodeproj")
                == "fpxubckwmzdfnkeeuxrgwyzdjjdt"
        )
        #expect(BuildState.derivedDataHash("/a").count == 28)
        #expect(BuildState.derivedDataHash("/a").allSatisfy { ("a"..."z").contains($0) })
    }

    // MARK: swift

    @Test func swiftDefaultsToTheCwdPackageAndItsBuildFolder() {
        #expect(probe(["/usr/bin/swift", "build"]) == .swiftPM(scratch: "/work/repo/.build"))
        #expect(probe(["swift", "test", "--filter", "X"]) == .swiftPM(scratch: "/work/repo/.build"))
        #expect(probe(["swift", "run", "tool"]) == .swiftPM(scratch: "/work/repo/.build"))
    }

    @Test func swiftPackagePathAndScratchPath() {
        #expect(probe(["swift", "test", "--package-path", "packages/Core"]) == .swiftPM(scratch: "/work/repo/packages/Core/.build"))
        #expect(probe(["swift", "build", "--package-path=/abs/P"]) == .swiftPM(scratch: "/abs/P/.build"))
        #expect(probe(["swift", "build", "-C", "/abs/P"]) == .swiftPM(scratch: "/abs/P/.build"))
        // A relative scratch path is from the cwd, not the package.
        #expect(probe(["swift", "test", "--package-path", "/abs/P", "--scratch-path", "s"]) == .swiftPM(scratch: "/work/repo/s"))
        #expect(probe(["swift", "test", "--scratch-path=/abs/s/../cov"]) == .swiftPM(scratch: "/abs/cov"))
        #expect(probe(["swift", "build", "--build-path", "/old"]) == .swiftPM(scratch: "/old"))
    }

    @Test func swiftArgsAfterDoubleDashAndOtherSubcommandsAreIgnored() {
        #expect(probe(["swift", "test", "--", "--scratch-path", "/x"]) == .swiftPM(scratch: "/work/repo/.build"))
        #expect(probe(["swift", "package", "resolve"]) == nil)
        #expect(probe(["swift"]) == nil)
        #expect(probe(["swift", "--version"]) == nil)
    }

    // MARK: xcodebuild

    @Test func xcodebuildProjectAndWorkspaceFolders() {
        #expect(probe(["xcodebuild", "build", "-project", "/p/App.xcodeproj"]) == xcode("/p/App.xcodeproj"))
        #expect(probe(["xcodebuild", "build", "-project", "apps/mac/App.xcodeproj/"]) == xcode("/work/repo/apps/mac/App.xcodeproj"))
        #expect(probe(["/usr/bin/xcodebuild", "-workspace", "W.xcworkspace", "-scheme", "S", "build"]) == xcode("/work/repo/W.xcworkspace"))
    }

    @Test func xcodebuildFindsTheOneProjectInTheCwd() {
        #expect(probe(["xcodebuild", "build"], entries: ["App.xcodeproj", "Sources"]) == xcode("/work/repo/App.xcodeproj"))
        #expect(probe(["xcodebuild", "build"], entries: ["A.xcodeproj", "B.xcodeproj"]) == nil)
        #expect(probe(["xcodebuild", "build"], entries: ["Package.swift"]) == nil)
        #expect(probe(["xcodebuild", "build"], entries: ["App.xcodeproj", "App.xcworkspace"]) == nil)
    }

    @Test func xcodebuildDerivedDataPathWinsLastOne() {
        #expect(probe(["xcodebuild", "-project", "/p/A.xcodeproj", "-derivedDataPath", "/one", "-derivedDataPath", "dd"])
            == .xcode(derivedData: "/work/repo/dd", products: nil))
        #expect(probe(["xcodebuild", "build", "-derivedDataPath", "/one"]) == .xcode(derivedData: "/one", products: nil))
    }

    @Test(arguments: [
        (["-configuration", "Release", "-destination", "platform=macOS"], "Release"),
        (["-configuration", "Debug", "-destination", "generic/platform=iOS Simulator"], "Debug-iphonesimulator"),
        (["-configuration", "Debug", "-destination", "platform=iOS Simulator,id=SIM-1"], "Debug-iphonesimulator"),
        (["-configuration", "Debug", "-destination", "generic/platform=iOS"], "Debug-iphoneos"),
        (["-configuration", "Debug", "-destination", "platform=macOS,variant=Mac Catalyst"], "Debug-maccatalyst"),
        (["-configuration", "Release", "-destination", "platform=visionOS Simulator"], "Release-xrsimulator"),
        (["-configuration", "Release", "-sdk", "iphonesimulator27.0"], "Release-iphonesimulator"),
        (["-configuration", "Release", "-sdk", "macosx"], "Release"),
        (["-configuration", "Release", "-sdk", "iphoneos", "-destination", "platform=macOS"], "Release-iphoneos"),
    ] as [([String], String)])
    func xcodebuildProductsFolderPerConfigurationAndPlatform(_ args: [String], _ products: String) {
        #expect(probe(["xcodebuild", "build", "-project", "/p/A.xcodeproj"] + args) == xcode("/p/A.xcodeproj", products: products))
    }

    /// Without a configuration (the scheme's or the project's default decides) or a known platform, build.db alone.
    @Test(arguments: [
        ["-destination", "platform=macOS"],
        ["-configuration", "Release"],
        ["-configuration", "Release", "-destination", "id=SIM-1"],
        ["-configuration", "Release", "-destination", "platform=PlayStation"],
    ])
    func xcodebuildWithoutConfigurationOrPlatformSkipsTheProductsCheck(_ args: [String]) {
        #expect(probe(["xcodebuild", "build", "-project", "/p/A.xcodeproj"] + args) == xcode("/p/A.xcodeproj"))
    }

    // MARK: XCSLOT_BUILD_DIR and unknown commands

    @Test func buildDirVariableWinsOverTheCommand() {
        let env = [BuildState.folderVariable: "packages/Core/.build"]
        #expect(probe(["scripts/test-package.sh", "x"], env: env) == .folder("/work/repo/packages/Core/.build"))
        #expect(probe(["swift", "build", "--scratch-path", "/s"], env: env) == .folder("/work/repo/packages/Core/.build"))
        #expect(probe(["sh"], env: [BuildState.folderVariable: "/abs"]) == .folder("/abs"))
        #expect(probe(["sh"], env: [BuildState.folderVariable: ""]) == nil, "empty = unset")
    }

    @Test func unknownCommandsHaveNoProbe() {
        #expect(probe(["scripts/test-package.sh", "dir"]) == nil)
        #expect(probe(["xcrun", "simctl", "bootstatus", "X"]) == nil)
        #expect(probe(["xcrun", "--sdk", "macosx", "xcodebuild", "build", "-project", "/p/A.xcodeproj"])
            == probe(["xcodebuild", "build", "-project", "/p/A.xcodeproj"]))
        #expect(probe(["xcrun", "-n", "swift", "build", "--scratch-path", "/s"]) == .swiftPM(scratch: "/s"))
        #expect(probe(["xcrun", "--find", "swift"]) == nil)
        #expect(probe([]) == nil)
    }

    // MARK: cold or warm

    final class Folder: Sendable {
        let url = FileManager.default.temporaryDirectory.appending(path: "slots-build-state-\(UUID().uuidString)")
        var path: String { url.path }
        func make(_ relative: String, directory: Bool = false) {
            let target = url.appending(path: relative)
            let dir = directory ? target : target.deletingLastPathComponent()
            try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if !directory { FileManager.default.createFile(atPath: target.path, contents: nil) }
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    @Test func swiftPMIsWarmWithEitherBuildDatabase() {
        let folder = Folder()
        #expect(BuildState.isCold(.swiftPM(scratch: folder.path)))
        folder.make("checkouts", directory: true)
        #expect(BuildState.isCold(.swiftPM(scratch: folder.path)), "resolved only")
        folder.make("out/Intermediates.noindex/XCBuildData/build.db")
        #expect(!BuildState.isCold(.swiftPM(scratch: folder.path)))
        let native = Folder()
        native.make("build.db")
        #expect(!BuildState.isCold(.swiftPM(scratch: native.path)))
    }

    @Test func xcodeNeedsTheBuildDatabaseAndTheProductsFolder() {
        let folder = Folder()
        #expect(BuildState.isCold(.xcode(derivedData: folder.path, products: nil)))
        folder.make("SourcePackages/checkouts", directory: true)
        #expect(BuildState.isCold(.xcode(derivedData: folder.path, products: nil)), "packages resolved only")
        folder.make("Build/Intermediates.noindex/XCBuildData/build.db")
        folder.make("Build/Products/Debug", directory: true)
        #expect(!BuildState.isCold(.xcode(derivedData: folder.path, products: nil)))
        #expect(!BuildState.isCold(.xcode(derivedData: folder.path, products: "Debug")))
        #expect(BuildState.isCold(.xcode(derivedData: folder.path, products: "Release")), "first Release after Debug")
        #expect(BuildState.isCold(.xcode(derivedData: folder.path, products: "Debug-iphonesimulator")), "first simulator build")
    }

    @Test func aNamedFolderIsWarmWithAnyBuildDatabase() {
        for marker in ["build.db", "out/Intermediates.noindex/XCBuildData/build.db", "Build/Intermediates.noindex/XCBuildData/build.db"] {
            let folder = Folder()
            #expect(BuildState.isCold(.folder(folder.path)))
            folder.make(marker)
            #expect(!BuildState.isCold(.folder(folder.path)), "\(marker)")
        }
    }

    @Test func detectIsNilWithoutAProbe() {
        #expect(BuildState.probe(command: ["true"], environment: [:], cwd: "/", derivedDataRoot: root).map(BuildState.isCold) == nil)
        let folder = Folder()
        let env = [BuildState.folderVariable: folder.path]
        #expect(BuildState.probe(command: ["true"], environment: env, cwd: "/", derivedDataRoot: root).map(BuildState.isCold) == true)
        folder.make("build.db")
        #expect(BuildState.probe(command: ["true"], environment: env, cwd: "/", derivedDataRoot: root).map(BuildState.isCold) == false)
    }

    // MARK: persisted and keyed

    @Test func ticketAndRecordCarryColdOptionally() throws {
        let ticket = Ticket(seq: 1, pid: 2, pool: "xcode", weight: 1, project: "p", worktree: "/w", label: "l", command: "c", enqueuedAt: Date(), cold: true)
        let (_, decoded) = try StoreCoding.encodeRoundTrip(ticket)
        #expect(decoded.cold == true)
        let old = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode"}"#.utf8))
        #expect(old.cold == nil)
        let wrongType = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode","cold":"yes"}"#.utf8))
        #expect(wrongType.cold == nil)

        let record = RunRecord(
            ticket: decoded, startedAt: nil, budget: 3, usedAtAdmission: 0, jobs: 1, cores: 1, endedAt: Date(), exit: 0, cpuSeconds: nil,
            peakMemoryBytes: nil
        )
        #expect(record.cold == true)
        let data = try StoreCoding.encoder().encode(record)
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: data).cold == true)
        let oldRecord = try StoreCoding.decoder().decode(RunRecord.self, from: Data(#"{"pool":"xcode","seq":1,"endedAt":"2026-11-16T10:00:00Z"}"#.utf8))
        #expect(oldRecord.cold == nil)

        #expect(TimelineMeta(ticket: decoded, startedAt: nil, parent: nil).cold == true)
        let meta = try StoreCoding.decoder().decode(TimelineMeta.self, from: StoreCoding.encoder().encode(TimelineMeta(ticket: decoded, startedAt: nil, parent: nil)))
        #expect(meta.cold == true)
    }

    func record(cold: Bool?, cores: Double, seq: UInt64) -> RunRecord {
        let end = Date(timeIntervalSince1970: 1_800_000_000 + Double(seq))
        var record = RunRecord(
            pool: "xcode", seq: seq, pid: 1, label: "test Core", command: "c", project: "p", worktree: "/w", weight: 1, budget: 3,
            usedAtAdmission: 0, jobs: 18, cores: 18, enqueuedAt: end.addingTimeInterval(-60), admittedAt: end.addingTimeInterval(-60),
            endedAt: end, exit: 0, cpuSeconds: cores * 60, peakMemoryBytes: nil
        )
        record.cold = cold
        return record
    }

    /// Cold and warm runs of one label are separate keys; records from before #751 (nil) count as warm.
    @Test func weightKeySeparatesColdFromWarm() {
        let warm = WeightSuggestion.Key(pool: "xcode", project: "p", label: "test Core")
        let cold = WeightSuggestion.Key(pool: "xcode", project: "p", label: "test Core", cold: true)
        #expect(warm != cold)
        #expect(WeightSuggestion.Key(record(cold: nil, cores: 1, seq: 0)) == warm)
        let records = (0..<5).map { record(cold: $0 < 3 ? nil : false, cores: 3, seq: UInt64($0)) }
            + (5..<10).map { record(cold: true, cores: 15, seq: UInt64($0)) }
        #expect(WeightSuggestion.suggest(records, for: warm, cores: 18, budget: 3) == 1)
        #expect(WeightSuggestion.suggest(records, for: cold, cores: 18, budget: 3) == 3)
    }

    @Test func historyAndWaitLinesShowCold() {
        let records = (0..<5).map { record(cold: true, cores: 15, seq: UInt64($0)) } + [record(cold: false, cores: 3, seq: 9)]
        let suggestions = WeightSuggestion.suggestions(records, cores: 18) { _ in 3 }
        let lines = RunHistory.table(records, suggestions: suggestions, timeZone: .gmt).split(separator: "\n")
        #expect(lines[1].contains("test Core (cold)") && lines[1].contains(" 3  "))
        #expect(lines[6].contains("test Core ") && !lines[6].contains("(cold)") && lines[6].contains(" -  "))
        let ticket = Ticket(seq: 1, pid: 2, pool: "xcode", weight: 2, project: "p", worktree: "/w/wt", label: "build", command: "c", enqueuedAt: Date(), cold: true)
        #expect(WaitMessage.describe(ticket, now: Date()).hasPrefix("p/wt \"build (cold)\" "))
        #expect(ticket.displayLabel == "build (cold)")
        var warm = ticket
        warm.cold = false
        #expect(warm.displayLabel == "build")
    }
}
