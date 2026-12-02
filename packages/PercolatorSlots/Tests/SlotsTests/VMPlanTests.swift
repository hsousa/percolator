import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct VMPlanTests {
    static let version = "Xcode 27.2\nBuild version 27C5001\n"

    @Test func buildVersionNamesTheImage() {
        #expect(VMPlan.xcodeBuild(versionOutput: Self.version) == "27C5001")
        #expect(VMPlan.xcodeBuild(versionOutput: "Xcode 27.2\n") == nil)
        #expect(VMPlan.xcodeBuild(versionOutput: "Build version ../x y\n") == nil)
        #expect(VMPlan.xcodeBuild(versionOutput: "Build version \n") == nil)
    }

    @Test func availability() {
        let list = "Source Name Disk Size State\nlocal xcslot-golden-27C5001 85 40 stopped\noci ghcr.io/x 1 1 stopped\n"
        #expect(VMAvailability.decide(tart: "/t", xcodeVersion: Self.version, tartList: list)
            == .available(image: "xcslot-golden-27C5001", xcodeBuild: "27C5001"))
        #expect(VMAvailability.decide(tart: nil, xcodeVersion: Self.version, tartList: nil) == .unavailable("tart not found (XCSLOT_TART or PATH)"))
        #expect(VMAvailability.decide(tart: "/t", xcodeVersion: nil, tartList: list) == .unavailable("cannot read the Xcode build (xcodebuild -version)"))
        #expect(VMAvailability.decide(tart: "/t", xcodeVersion: Self.version, tartList: nil) == .unavailable("tart list failed"))
        #expect(VMAvailability.decide(tart: "/t", xcodeVersion: Self.version, tartList: "local other 1 1 stopped\n")
            == .unavailable("no image xcslot-golden-27C5001 for this Mac's Xcode"))
    }

    @Test func hostBuildReplacesTheActionAndSignsAdHoc() {
        let arguments = VMPlan.hostBuildArguments(["test", "-scheme", "test", "-destination", "platform=macOS"], derivedData: "/d")
        #expect(arguments == [
            "-scheme", "test", "-destination", "platform=macOS", "build-for-testing",
            "CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=-", "DEVELOPMENT_TEAM=", "-derivedDataPath", "/d",
        ])
    }

    @Test func theCallersSigningAndDerivedDataWin() {
        let arguments = VMPlan.hostBuildArguments(
            ["-quiet", "test-without-building", "build", "clean", "CODE_SIGN_IDENTITY=Mine", "-derivedDataPath", "/mine"], derivedData: "/d"
        )
        #expect(arguments == [
            "-quiet", "clean", "CODE_SIGN_IDENTITY=Mine", "-derivedDataPath", "/mine", "build-for-testing",
            "CODE_SIGN_STYLE=Manual", "DEVELOPMENT_TEAM=",
        ])
    }

    /// An action after a flag the engine doesn't know is still an action: left in, the host would run the tests.
    @Test func anActionAfterAValuelessFlagIsReplaced() {
        let arguments = VMPlan.hostBuildArguments(["-someNewSwitch", "test", "-enableCodeCoverage", "YES", "test"], derivedData: "/d")
        #expect(Array(arguments.prefix(4)) == ["-someNewSwitch", "-enableCodeCoverage", "YES", "build-for-testing"])
        #expect(!arguments.contains("test"))
    }

    @Test func valuesAndPrebuiltRuns() {
        #expect(VMPlan.value(of: "-project", in: ["-project", "a", "-project", "b"]) == "b")
        #expect(VMPlan.value(of: "-project", in: ["-project"]) == nil)
        #expect(VMPlan.prebuiltTestRun(["test-without-building", "-xctestrun", "x.xctestrun"]) == "x.xctestrun")
        #expect(VMPlan.prebuiltTestRun(["test", "-xctestrun", "x.xctestrun"]) == nil)
        #expect(VMPlan.prebuiltTestRun(["test-without-building", "-scheme", "S"]) == nil)
    }

    @Test func guestArgumentsDropTheCallersResultBundle() {
        #expect(VMPlan.guestTestArguments(["-only-testing:A", "-resultBundlePath", "r", "-retry-tests-on-failure"], xctestrun: "/x") == [
            "test-without-building", "-xctestrun", "/x", "-destination", "platform=macOS", "-only-testing:A", "-retry-tests-on-failure",
        ])
    }

    @Test func guestEnvironmentIsTestRunnerVariablesOnly() {
        let script = VMPlan.guestEnvironmentScript([
            "TEST_RUNNER_B": "it's", "TEST_RUNNER_A": "1\n2", "HOME": "/h", "XCSLOT_HOME": "/s", "SECRET": "x",
            "TEST_RUNNER_BAD;rm": "x", "XCSLOT_DISABLE": "0",
        ])
        #expect(script == "export TEST_RUNNER_A='1\n2'\nexport TEST_RUNNER_B='it'\\''s'\nexport XCSLOT_DISABLE='1'\n")
    }

    @Test func displayKnobTakesTartResolutionsOnly() {
        #expect(VMPlan.display(nil) == .unset)
        #expect(VMPlan.display("") == .unset)
        #expect(VMPlan.display("1440x900pt") == .set("1440x900pt"))
        #expect(VMPlan.display("1920x1080px") == .set("1920x1080px"))
        #expect(VMPlan.display("1680x1050") == .set("1680x1050"))
        #expect(VMPlan.display(" 1440x900pt\n") == .set("1440x900pt"))
        for bad in ["1440", "x900", "1440x", "0x900pt", "1440x900em", "1440x900pt;rm", "-1440x900", "99999x900", "1440X900"] {
            #expect(VMPlan.display(bad) == .invalid, "\(bad)")
        }
    }

    @Test func copyRootsThatAreNotACheckoutAreRefused() {
        #expect(VMPlan.refusedCopyRoot("/", home: "/Users/a") != nil)
        #expect(VMPlan.refusedCopyRoot("/Users/a", home: "/Users/a/") != nil)
        #expect(VMPlan.refusedCopyRoot("/Users", home: "/Users/a") != nil)
        #expect(VMPlan.refusedCopyRoot("/Users/a/p", home: "/Users/a") == nil)
        #expect(VMPlan.refusedCopyRoot("/tmp/p", home: "/Users/a") == nil)
        for shared in ["/tmp", "/private/tmp/", "/var/tmp", "/Applications", "/Volumes", "/Users/a/Desktop", "/Users/a/Documents",
                       "/Users/a/Downloads", "/Users/a/Library"] {
            #expect(VMPlan.refusedCopyRoot(shared, home: "/Users/a") != nil, "\(shared)")
        }
    }

    @Test func copySetRules() {
        #expect(VMPlan.isCopied("Sources/a.swift", git: false))
        #expect(!VMPlan.isCopied(".git/config", git: false))
        #expect(!VMPlan.isCopied("pkg/.build/x", git: false))
        #expect(!VMPlan.isCopied("DerivedData/x", git: false))
        // git decides what is ignored; only our own folder is always left out.
        #expect(VMPlan.isCopied("DerivedData/tracked", git: true))
        #expect(!VMPlan.isCopied(".build/xcslot-vm/results/x", git: true))
        #expect(!VMPlan.isCopied("sub/.build/xcslot-vm/x", git: true))
    }

    @Test func gitCopySetSkipsDeletedAndOwnFiles() {
        let output = Data("a\0gone\0.build/xcslot-vm/x\0with\nnewline\0".utf8)
        #expect(VMPlan.gitCopySet(output) { $0 != "gone" } == ["a", "with\nnewline"])
    }

    @Test func slots() {
        #expect(VMPlan.slot(ticket: "vm:12", pid: 5) == "vm12-pid5")
        #expect(VMPlan.slot(ticket: "xcode:12", pid: 5) == "pid5")
        #expect(VMPlan.slot(ticket: "vm:x", pid: 5) == "pid5")
        #expect(VMPlan.slot(ticket: nil, pid: 5) == "pid5")
    }

    @Test func sweepSparesLiveSeatsAndForeignNames() {
        let names = [
            "xcslot-run-vm1", "xcslot-run-vm2", "xcslot-run-pid7", "xcslot-run-pid8", "xcslot-keep-vm3", "percolator-run-vm1",
            "xcslot-run-other", "xcslot-golden-27C5001",
        ]
        #expect(VMPlan.leftoverClones(names, liveSeats: [2]) { $0 == 8 } == ["xcslot-run-vm1", "xcslot-run-pid7"])
        #expect(VMPlan.leftoverClones(names, liveSeats: nil) { $0 == 8 } == ["xcslot-run-pid7"])
    }

    /// ADR 0030: each home has its own `vm` pool and seqs, so a seat-named clone may be another store's. A clone names its
    /// stage's pid too and goes only once that process is gone, whatever store the sweeper reads.
    @Test func aCloneWithItsPidGoesOnlyWhenThePidIsDead() {
        let names = ["xcslot-run-vm1-pid7", "xcslot-run-vm1-pid8", "xcslot-run-vm2-pid9", "xcslot-run-vm3-pidx"]
        #expect(VMPlan.leftoverClones(names, liveSeats: [1, 2]) { $0 == 8 } == ["xcslot-run-vm1-pid7", "xcslot-run-vm2-pid9"])
        #expect(VMPlan.leftoverClones(names, liveSeats: nil) { $0 == 8 } == ["xcslot-run-vm1-pid7", "xcslot-run-vm2-pid9"])
    }

    @Test func retention() {
        #expect(VMPlan.resultsKeep(nil) == 5)
        #expect(VMPlan.resultsKeep("") == 5)
        #expect(VMPlan.resultsKeep("2") == 2)
        #expect(VMPlan.resultsKeep("0") == nil)
        #expect(VMPlan.resultsKeep("x") == nil)
        let names = ["20260101-000000-vm1", "20260102-000000-vm2", "20260103-000000-vm3", "20260104-000000-vm4", "notes"]
        #expect(VMPlan.staleResults(names, keep: 2) { $0 == "20260101-000000-vm1" } == ["20260102-000000-vm2"])
        #expect(VMPlan.staleResults(names, keep: 9) { _ in false }.isEmpty)
    }

    private func log(_ chunks: String...) -> GuestLog {
        var log = GuestLog()
        for chunk in chunks { log.consume(Data(chunk.utf8)) }
        return log
    }

    @Test func guestLogReadsAcrossChunks() {
        #expect(log("\t Executed 3 te", "sts, with 0 failures\n").ranTests)
        #expect(log("Executed 1 test, with 0 failures").ranTests)
        #expect(log("✔ Test run with 2 tests in 1 suite passed\n").ranTests)
        #expect(!log("Executed 0 tests, with 0 failures\n", "Test run with 0 tests passed\n").ranTests)
        #expect(log("x\nRestarting after unexpected", " exit, crash\n").restarted)
    }

    @Test func parallelTestingPrintsCasesInsteadOfASummary() {
        #expect(log("Test case 'A.testB()' passed on 'My Mac - App (1)' (0.1 seconds)\n").ranTests)
        #expect(log("Test case '-[A testB]' failed on 'Clone 1 of My Mac' (0.1 seconds)\n").ranTests)
        #expect(!log("Test case 'A.testB()' skipped on 'My Mac' (0 seconds)\n").ranTests)
    }

    @Test func theTestRunIsTheOneTheCommandAsksFor() {
        let old = Date(timeIntervalSince1970: 100), new = Date(timeIntervalSince1970: 200)
        func choose(_ runs: [(String, Date)], scheme: String? = "App", plan: String? = nil) -> VMPlan.TestRunChoice {
            VMPlan.testRun(runs.map { (name: $0.0, modified: $0.1) }, scheme: scheme, plan: plan, since: new)
        }
        #expect(choose([("App_macosx27.0.xctestrun", old), ("App_macosx27.2.xctestrun", new), ("Info.plist", new)])
            == .found("App_macosx27.2.xctestrun"))
        // Nothing rewritten: what is there.
        #expect(choose([("App_macosx.xctestrun", old)]) == .found("App_macosx.xctestrun"))
        #expect(choose([("App_macosx.xctestrun", new), ("Other_macosx.xctestrun", new)]) == .found("App_macosx.xctestrun"))
        let plans = [("App_Unit_macosx.xctestrun", new), ("App_Stress_macosx.xctestrun", new)]
        #expect(choose(plans) == .ambiguous(["App_Stress_macosx.xctestrun", "App_Unit_macosx.xctestrun"]))
        #expect(choose(plans, plan: "Unit") == .found("App_Unit_macosx.xctestrun"))
        #expect(choose(plans, plan: "Gone") == .missing)
        #expect(choose([]) == .missing)
        #expect(choose([("T_macosx.xctestrun", new)], scheme: nil) == .found("T_macosx.xctestrun"))
    }

    @Test func exitMapping() {
        let passed = log("Executed 2 tests\n")
        #expect(VMPlan.testExit(status: 0, log: passed) == (0, nil))
        #expect(VMPlan.testExit(status: 0, log: GuestLog()).status == 1)
        #expect(VMPlan.testExit(status: 0, log: log("Executed 2 tests\nRestarting after unexpected exit\n")).status == 1)
        #expect(VMPlan.testExit(status: 65, log: GuestLog()) == (65, nil))
        #expect(VMPlan.testExit(status: 124, log: GuestLog()) == (124, nil))
        #expect([75, 124, 5, 130].map { VMPlan.stepExit(Int32($0)) } == [75, 124, 1, 1])
    }
}
