import Darwin
import Foundation
@testable import Slots
import Testing

/// The `xcodebuild` shim's VM routing, over `FakeVM`'s `tart`, `xcodebuild` and `xcrun`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct VMRouteCLITests {
    struct Fixture {
        let base: VMTestCLITests.Fixture

        /// `ui`: the project declares a UI test target; `built`: the bundles its build's `.xctestrun` holds.
        init(ui: Bool = true, built: [String] = ["Unit", "UI"]) throws {
            base = try VMTestCLITests.Fixture()
            let target = ui ? #"U = { isa = PBXNativeTarget; name = UI; productType = "com.apple.product-type.bundle.ui-testing"; };"# : ""
            try base.write("{ objects = { \(target) }; }", to: "App.xcodeproj/project.pbxproj")
            try base.set("testrun", String(decoding: Self.testRun(built), as: UTF8.self))
        }

        static func testRun(_ targets: [String]) throws -> Data {
            let entries = targets.map { name in
                (name, ["BlueprintName": name, "IsUITestBundle": name.hasPrefix("UI"), "TestHostPath": "__TESTROOT__/Debug/\(name).app"] as [String: Any])
            }
            return try PropertyListSerialization.data(fromPropertyList: Dictionary(uniqueKeysWithValues: entries), format: .xml, options: 0)
        }

        static let command = ["test", "-scheme", "App", "-destination", "platform=macOS"]

        var derived: String { base.project.appending(path: ".build/xcslot-vm/DerivedData").path }

        /// The test split (`TestSplitCLITests`) is off: an unrouted run here is one plain invocation.
        func environment(_ extra: [String: String]) -> [String: String] {
            base.environment(["XCSLOT_XCRUN": "\(FakeVM.directory.path)/fake-xcrun", "XCSLOT_TEST_SPLIT": "0"].merging(extra) { $1 })
        }

        func launch(_ arguments: [String] = command, tool: String = "xcodebuild", env: [String: String] = [:]) throws -> CLIJob {
            try base.box.launch(["shim", tool, "--"] + arguments, cwd: base.project, env: environment(env))
        }

        func run(
            _ arguments: [String] = command, tool: String = "xcodebuild", env: [String: String] = [:]
        ) async throws -> (status: Int32?, job: CLIJob) {
            let job = try launch(arguments, tool: tool, env: env)
            return (await job.wait(), job)
        }

        func history() -> String {
            (try? String(contentsOf: base.box.home.appending(path: "v1/history/runs.jsonl"), encoding: .utf8)) ?? ""
        }

        /// The mark a UI run on this screen for lack of a VM leaves for the daemon (#1045).
        var markedScreenRun: Bool { base.exists(base.box.home.appending(path: "v1/vm-screen-run")) }

        /// The command ran as given: one plain invocation, no VM.
        func expectUntouched(_ job: CLIJob, command: [String] = command) {
            #expect(base.lines("builds").count == 1, "\(job.stderr)")
            #expect(base.lines("builds").first?.hasPrefix(command.joined(separator: " ")) == true, "\(base.lines("builds"))")
            #expect(base.lines("builds").first?.contains("build-for-testing") == false)
            #expect(base.lines("calls").allSatisfy { !$0.hasPrefix("clone") })
            #expect(base.lines("host-tests").isEmpty)
        }
    }

    @Test func aProjectWithoutUITestsRunsAsBefore() async throws {
        let fixture = try Fixture(ui: false)
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        fixture.expectUntouched(result.job)
        #expect(!result.job.stderr.contains("VM"), "\(result.job.stderr)")
    }

    @Test func aSelectionWithoutUITestsRunsAsBefore() async throws {
        let fixture = try Fixture()
        let command = Fixture.command + ["-only-testing:Unit"]
        let result = try await fixture.run(command)
        #expect(result.status == 0)
        fixture.expectUntouched(result.job, command: command)
    }

    @Test(arguments: [["XCSLOT_DISABLE": "1"], ["XCSLOT_TICKET": "tests:1"]])
    func optedOutByTheEnvironment(environment: [String: String]) async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: environment)
        #expect(result.status == 0, "\(result.job.stderr)")
        fixture.expectUntouched(result.job)
    }

    /// Off the VM (`XCSLOT_VM=0`, `uiTests.vm: false`) is "no VM", not "unrouted" (#1011): the UI side runs on this screen
    /// in pool `screen`, and the screen guard still applies.
    @Test(arguments: [false, true])
    func theVMOptOutsRunOnThisScreen(byTheProject: Bool) async throws {
        let fixture = try Fixture()
        if byTheProject { try fixture.base.write(#"{"uiTests": {"vm": false}}"#, to: ".percolator.json") }
        let result = try await fixture.run(Fixture.command + ["-derivedDataPath", "DD"], env: byTheProject ? [:] : ["XCSLOT_VM": "0"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("calls").allSatisfy { !$0.hasPrefix("clone") })
        #expect(!fixture.base.lines("host-tests").isEmpty)
        #expect(fixture.history().contains(#""pool":"screen""#), "\(fixture.history())")
        #expect(!fixture.markedScreenRun)
    }

    @Test(arguments: [false, true])
    func theVMOptOutsAreRefusedWhenTheScreenIsNot(byTheProject: Bool) async throws {
        let fixture = try Fixture()
        if byTheProject { try fixture.base.write(#"{"uiTests": {"vm": false}}"#, to: ".percolator.json") }
        let result = try await fixture.run(
            Fixture.command + ["-derivedDataPath", "DD"],
            env: (byTheProject ? [:] : ["XCSLOT_VM": "0"]).merging(["XCSLOT_UI_SCREEN": "0"]) { $1 }
        )
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains(VMRoute.screenRefused), "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").isEmpty)
    }

    @Test func anUnreadableProjectRunsAsBeforeWithANote() async throws {
        let fixture = try Fixture()
        try fixture.base.write("{ nope", to: "App.xcodeproj/project.pbxproj")
        let result = try await fixture.run()
        #expect(result.status == 0)
        fixture.expectUntouched(result.job)
        #expect(result.job.stderr.contains("xcslot: Mac UI test routing skipped: cannot read"), "\(result.job.stderr)")
    }

    @Test func aMixedRunSplitsAndMerges() async throws {
        let fixture = try Fixture()
        let bundle = fixture.base.box.dir.appending(path: "out/all.xcresult")
        try fixture.base.set("host-status", "65")
        let result = try await fixture.run(Fixture.command + ["-resultBundlePath", bundle.path])
        #expect(result.status == 65, "\(result.job.stderr)")
        let build = try #require(fixture.base.lines("builds").first)
        #expect(build.contains("build-for-testing CODE_SIGN_STYLE=Manual"), "\(build)")
        #expect(build.contains("-derivedDataPath \(fixture.derived)"), "\(build)")
        #expect(fixture.base.lines("builds").count == 1)
        let host = fixture.base.text("host-tests")
        #expect(host.contains("-xctestrun \(fixture.derived)/Build/Products/App_macosx.xctestrun"), "\(host)")
        #expect(host.contains("-skip-testing:UI") && !host.contains("-scheme"), "\(host)")
        let guest = fixture.base.text("test-args")
        #expect(guest.contains("-only-testing:UI") && !guest.contains("skip-testing"), "\(guest)")
        #expect(result.job.stderr.contains("xcslot: Mac UI tests → VM (1 UI targets)"), "\(result.job.stderr)")
        let output = result.job.stdout
        let guestAt = try #require(output.range(of: "Executed 1 test"))
        let hostAt = try #require(output.range(of: "HOST OUTPUT"))
        #expect(guestAt.lowerBound < hostAt.lowerBound)
        let merged = try String(contentsOf: bundle.appending(path: "Info"), encoding: .utf8)
        #expect(merged.contains("host") && merged.contains("xcslot-run-vm"), "\(merged)")
        let history = fixture.history()
        for label in ["xcodebuild test App macosx host", "test xcodebuild test App macosx vm", "vm xcodebuild test App macosx"] {
            #expect(history.contains(label), "no run labelled \(label) in \(history)")
        }
        #expect(fixture.base.clones.isEmpty)
        for pool in ["vm", "xcode", "tests"] { #expect(fixture.base.box.tickets(pool).isEmpty) }
    }

    @Test func xcrunIsRoutedToo() async throws {
        let fixture = try Fixture()
        // The real tool behind the shim is a fake `xcrun` on PATH that is never reached for a routed run.
        let xcrun = try fixture.base.box.makeDir("bin").appending(path: "xcrun")
        try FileManager.default.createSymbolicLink(at: xcrun, withDestinationURL: FakeVM.directory.appending(path: "fake-xcrun"))
        let result = try await fixture.run(
            ["xcodebuild"] + Fixture.command, tool: "xcrun",
            env: ["PATH": "\(xcrun.deletingLastPathComponent().path):\(FakeVM.directory.path):/usr/bin:/bin"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func aUIOnlyRunUsesOnlyTheVM() async throws {
        let fixture = try Fixture()
        let bundle = fixture.base.box.dir.appending(path: "ui.xcresult")
        let result = try await fixture.run(Fixture.command + ["-only-testing:UI/A", "-resultBundlePath", bundle.path])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").isEmpty)
        #expect(fixture.base.text("test-args").contains("-only-testing:UI/A"))
        #expect(fixture.base.exists(bundle.appending(path: "Info")))
        #expect(!fixture.markedScreenRun)
    }

    @Test func aTestRunWithoutUIBundlesRunsOnThisMacWithoutRebuilding() async throws {
        let fixture = try Fixture(built: ["Unit"])
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("builds").count == 1)
        #expect(fixture.base.lines("host-tests").count == 1)
        #expect(fixture.base.lines("calls").allSatisfy { !$0.hasPrefix("clone") })
        #expect(!result.job.stderr.contains("Mac UI tests"), "\(result.job.stderr)")
    }

    @Test func aPrebuiltTestRunIsSplitWithoutABuild() async throws {
        let fixture = try Fixture()
        try fixture.base.write(String(decoding: try Fixture.testRun(["Unit", "UI"]), as: UTF8.self), to: "Products/P.xctestrun")
        let result = try await fixture.run(["test-without-building", "-xctestrun", "Products/P.xctestrun"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("builds").isEmpty)
        #expect(fixture.base.text("host-tests").contains("-skip-testing:UI"))
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func testWithoutBuildingFindsTheSchemesTestRun() async throws {
        let fixture = try Fixture()
        try fixture.base.write(String(decoding: try Fixture.testRun(["UI"]), as: UTF8.self), to: "DD/Build/Products/App_macosx.xctestrun")
        let result = try await fixture.run(["test-without-building", "-scheme", "App", "-derivedDataPath", "DD"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("builds").isEmpty)
        #expect(fixture.base.text("test-args").contains("DD/Build/Products/App_macosx.xctestrun"))
    }

    @Test func withoutAnImageUITestsRunOnThisScreen() async throws {
        let fixture = try Fixture()
        try fixture.base.set("no-image")
        let result = try await fixture.run(Fixture.command + ["-derivedDataPath", "DD"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("xcslot: no VM for Mac UI tests, running on this screen (xcslot vm image create)"), "\(result.job.stderr)")
        let build = try #require(fixture.base.lines("builds").first)
        #expect(!build.contains("CODE_SIGN") && !build.contains("xcslot-vm"), "\(build)")
        let tests = fixture.base.lines("host-tests")
        #expect(tests.count == 2, "\(tests)")
        #expect(tests.contains { $0.contains("-only-testing:UI") } && tests.contains { $0.contains("-skip-testing:UI") })
        #expect(fixture.history().contains(#""pool":"screen""#), "\(fixture.history())")
        #expect(fixture.base.lines("calls").allSatisfy { !$0.hasPrefix("clone") })
        #expect(fixture.markedScreenRun)
    }

    /// #1011: without a VM and with the screen off limits nothing builds or runs; the setup notice still learns of it.
    @Test(arguments: [(["XCSLOT_UI_SCREEN": "0"], nil), ([:], #"{"uiTests": {"screen": false}}"#)] as [([String: String], String?)])
    func theScreenOffLimitsRefusesBeforeTheBuild(env: [String: String], project: String?) async throws {
        let fixture = try Fixture()
        try fixture.base.set("no-image")
        if let project { try fixture.base.write(project, to: ".percolator.json") }
        let result = try await fixture.run(Fixture.command + ["-derivedDataPath", "DD"], env: env)
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains(VMRoute.screenRefused), "\(result.job.stderr)")
        #expect(fixture.base.lines("builds").isEmpty && fixture.base.lines("host-tests").isEmpty)
        #expect(fixture.markedScreenRun)
    }

    @Test func thePrebuiltRunIsRefusedToo() async throws {
        let fixture = try Fixture()
        try fixture.base.set("no-image")
        try fixture.base.write(String(decoding: try Fixture.testRun(["Unit", "UI"]), as: UTF8.self), to: "Products/P.xctestrun")
        let result = try await fixture.run(
            ["test-without-building", "-xctestrun", "Products/P.xctestrun"], env: ["XCSLOT_UI_SCREEN": "0"]
        )
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").isEmpty)
    }

    /// The environment (the daemon's per-launch choice) wins over the file.
    @Test func theEnvironmentAllowsTheScreenOverTheFile() async throws {
        let fixture = try Fixture()
        try fixture.base.set("no-image")
        try fixture.base.write(#"{"uiTests": {"screen": false}}"#, to: ".percolator.json")
        let result = try await fixture.run(Fixture.command + ["-derivedDataPath", "DD"], env: ["XCSLOT_UI_SCREEN": "1"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.history().contains(#""pool":"screen""#), "\(fixture.history())")
    }

    /// With a VM the screen setting changes nothing.
    @Test func withAVMTheScreenSettingIsMoot() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["XCSLOT_UI_SCREEN": "0"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func aMissingTartMarksTheScreenRun() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(
            Fixture.command + ["-derivedDataPath", "DD"], env: ["XCSLOT_TART": "/nonexistent/tart"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.markedScreenRun, "\(result.job.stderr)")
    }

    @Test func aFailedBuildEndsTheRunWithItsStatus() async throws {
        let fixture = try Fixture()
        try fixture.base.set("build-status", "65")
        let result = try await fixture.run()
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").isEmpty && fixture.base.lines("test-args").isEmpty)
        #expect(fixture.base.box.tickets("vm").isEmpty)
    }

    @Test(arguments: ["no-host-bundle", "merge-fails"])
    func aBundleThatCannotBeMergedKeepsOne(file: String) async throws {
        let fixture = try Fixture()
        try fixture.base.set(file)
        let bundle = fixture.base.box.dir.appending(path: "all.xcresult")
        let result = try await fixture.run(Fixture.command + ["-resultBundlePath", bundle.path])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.exists(bundle.appending(path: "Info")), "\(result.job.stderr)")
    }

    @Test func withoutADestinationAMacProjectIsRouted() async throws {
        let fixture = try Fixture()
        try fixture.base.write(
            #"{ objects = { U = { isa = PBXNativeTarget; name = UI; productType = "com.apple.product-type.bundle.ui-testing"; buildConfigurationList = L; }; L = { buildConfigurations = (C); }; C = { buildSettings = { SDKROOT = macosx; }; }; }; }"#,
            to: "App.xcodeproj/project.pbxproj"
        )
        let result = try await fixture.run(["test", "-scheme", "App"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("host-tests").contains("-destination platform=macOS"), "\(fixture.base.text("host-tests"))")
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func withoutADestinationAnUnclearPlatformRunsAsBefore() async throws {
        let fixture = try Fixture()
        let command = ["test", "-scheme", "App"]
        let result = try await fixture.run(command)
        #expect(result.status == 0, "\(result.job.stderr)")
        fixture.expectUntouched(result.job, command: command)
    }

    @Test func anExistingResultBundleIsLeftToXcodebuild() async throws {
        let fixture = try Fixture()
        let command = Fixture.command + ["-resultBundlePath", fixture.base.box.dir.path]
        let result = try await fixture.run(command)
        fixture.expectUntouched(result.job, command: command)
    }

    @Test func anUnreadableBuiltTestRunIsRunHereWithoutRebuilding() async throws {
        let fixture = try Fixture()
        try fixture.base.set("testrun", "garbage")
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.lines("builds").count == 1)
        #expect(fixture.base.lines("host-tests").count == 1)
        #expect(!fixture.base.text("host-tests").contains("-skip-testing"))
        #expect(result.job.stderr.contains("xcslot: Mac UI test routing skipped: cannot read"), "\(result.job.stderr)")
        #expect(result.job.stderr.contains("running on this screen"), "\(result.job.stderr)")
        #expect(fixture.history().contains(#""pool":"screen""#), "\(fixture.history())")
    }

    @Test func anUnreadableBuiltTestRunIsRefusedWhenTheScreenIsNot() async throws {
        let fixture = try Fixture()
        try fixture.base.set("testrun", "garbage")
        let result = try await fixture.run(env: ["XCSLOT_UI_SCREEN": "0"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").isEmpty)
        #expect(result.job.stderr.contains("routing skipped: cannot read"), "\(result.job.stderr)")
        #expect(result.job.stderr.contains(VMRoute.screenRefused), "\(result.job.stderr)")
        #expect(!result.job.stderr.contains("running on this screen"), "\(result.job.stderr)")
    }

    @Test func anUnreadableTestRunWithoutAVMStillMarksTheScreenRun() async throws {
        let fixture = try Fixture()
        try fixture.base.set("testrun", "garbage")
        let result = try await fixture.run(
            Fixture.command + ["-derivedDataPath", "DD"], env: ["XCSLOT_TART": "/nonexistent/tart"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("routing skipped: cannot read"), "\(result.job.stderr)")
        #expect(fixture.markedScreenRun, "\(result.job.stderr)")
    }

    /// App-hosted unit tests and UI tests launch the same app: never at once on one screen.
    @Test(arguments: [false, true])
    func withoutAVMTheSidesTakeTurns(signalled: Bool) async throws {
        let fixture = try Fixture()
        try fixture.base.set("no-image")
        try fixture.base.set("host-blocks")
        let job = try fixture.launch(Fixture.command + ["-derivedDataPath", "DD"])
        #expect(await waitFor { fixture.base.lines("host-tests").count == 1 }, "\(job.stderr)")
        #expect(await staysFalse(for: .milliseconds(500)) { fixture.base.lines("host-tests").count > 1 })
        if signalled {
            job.signal(SIGTERM)
            #expect(await job.wait() == 143, "\(job.stderr)")
            #expect(fixture.base.lines("host-tests").count == 1)
        } else {
            try fixture.base.set("go")
            #expect(await job.wait() == 0, "\(job.stderr)")
            #expect(fixture.base.lines("host-tests").count == 2)
        }
    }

    @Test func aWorkspacesProjectsAreRead() async throws {
        let fixture = try Fixture()
        let reference = #"<Workspace version="1.0"><FileRef location="group:App.xcodeproj"></FileRef></Workspace>"#
        try fixture.base.write(reference, to: "App.xcworkspace/contents.xcworkspacedata")
        let result = try await fixture.run(Fixture.command + ["-workspace", "App.xcworkspace"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func anUnreadableWorkspaceRunsAsBeforeWithANote() async throws {
        let fixture = try Fixture()
        let command = Fixture.command + ["-workspace", "Gone.xcworkspace"]
        let result = try await fixture.run(command)
        fixture.expectUntouched(result.job, command: command)
        #expect(result.job.stderr.contains("cannot read"), "\(result.job.stderr)")
    }

    @Test func aSchemeWithoutATestRunRunsAsBefore() async throws {
        let fixture = try Fixture()
        let command = ["test-without-building", "-scheme", "App", "-derivedDataPath", "DD"]
        let result = try await fixture.run(command)
        #expect(result.job.stderr.contains("routing skipped: no .xctestrun"), "\(result.job.stderr)")
        #expect(fixture.base.lines("test-args").isEmpty)
        #expect(fixture.base.lines("host-tests").count == 1)
    }

    @Test func aPrebuiltRunWithoutUIBundlesRunsAsBefore() async throws {
        let fixture = try Fixture()
        try fixture.base.write(String(decoding: try Fixture.testRun(["Unit"]), as: UTF8.self), to: "P.xctestrun")
        let result = try await fixture.run(["test-without-building", "-xctestrun", "P.xctestrun"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("host-tests").hasPrefix("test-without-building -xctestrun P.xctestrun"))
        #expect(fixture.base.lines("test-args").isEmpty)
    }

    @Test func aCheckoutThatCannotBeCopiedCountsAsNoVM() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(
            Fixture.command + ["-derivedDataPath", "DD"], env: ["HOME": fixture.base.project.path]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("no VM for Mac UI tests"), "\(result.job.stderr)")
        #expect(fixture.base.lines("host-tests").count == 2)
        #expect(!fixture.markedScreenRun, "an image wouldn't help this checkout")
    }

    @Test func aDirectoryWithoutAProjectRunsAsBefore() async throws {
        let fixture = try Fixture()
        try FileManager.default.removeItem(at: fixture.base.project.appending(path: "App.xcodeproj"))
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        fixture.expectUntouched(result.job)
    }

    @Test func aJSONProjectsXcconfigSaysItsPlatform() async throws {
        let fixture = try Fixture()
        try FileManager.default.removeItem(at: fixture.base.project.appending(path: "App.xcodeproj/project.pbxproj"))
        try fixture.base.write(
            #"{ "configurations": [{ "file": "App.xcconfig" }], "targets": [{ "name": "UI", "product-type": "bundle.ui-testing" }] }"#,
            to: "App.xcodeproj/project.xcproj"
        )
        try fixture.base.write("SDKROOT = macosx\n", to: "App.xcconfig")
        let result = try await fixture.run(["test", "-scheme", "App"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.base.text("test-args").contains("-only-testing:UI"))
    }

    @Test func aSchemesTestRunIsLookedForInXcodesDerivedData() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["test-without-building", "-scheme", "App"])
        #expect(result.job.stderr.contains("/App-"), "\(result.job.stderr)")
    }

    @Test func aResultPathThatCannotBeWrittenIsNoted() async throws {
        let fixture = try Fixture()
        try fixture.base.write("a file", to: "taken")
        let bundle = fixture.base.project.appending(path: "taken/all.xcresult")
        let result = try await fixture.run(Fixture.command + ["-resultBundlePath", bundle.path])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("xcslot: cannot write \(bundle.path)"), "\(result.job.stderr)")
    }

    @Test func aSignalEndsBothSides() async throws {
        let fixture = try Fixture()
        try fixture.base.set("test-blocks")
        try fixture.base.set("host-blocks")
        let job = try fixture.launch()
        #expect(await waitFor { !fixture.base.lines("test-args").isEmpty && !fixture.base.lines("host-tests").isEmpty }, "\(job.stderr)")
        job.signal(SIGTERM)
        #expect(await job.wait() == 143, "\(job.stderr)")
        #expect(fixture.base.clones.isEmpty && fixture.base.running.isEmpty)
        for pool in ["vm", "xcode", "tests"] { #expect(await waitFor { fixture.base.box.tickets(pool).isEmpty }) }
    }
}
