import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct VMRouteGateTests {
    @Test(arguments: [
        ["xcodebuild", "test", "-scheme", "App", "-destination", "platform=macOS"],
        ["xcodebuild", "test", "-scheme", "App"],
        ["/usr/bin/xcodebuild", "-scheme", "App", "-destination", "platform=macOS,arch=arm64", "test-without-building"],
        ["xcrun", "xcodebuild", "test", "-scheme", "App"],
        ["xcodebuild", "clean", "build", "test", "-scheme", "App", "-sdk", "macosx"],
        ["xcodebuild", "test", "-destination", "platform=macOS", "-destination", "platform=macOS,variant=Mac Catalyst"],
        ["xcodebuild", "test", "-xctestrun", "A.xctestrun"],
    ])
    func routes(command: [String]) {
        #expect(VMRoute.isCandidate(command, environment: [:]))
    }

    @Test(arguments: [
        ["xcodebuild", "build", "-scheme", "App"],
        ["xcodebuild", "build-for-testing", "-scheme", "App"],
        ["xcodebuild", "-scheme", "test"],
        ["xcodebuild", "archive", "test", "-scheme", "App"],
        ["xcodebuild", "test", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "test", "-showTestPlans", "-scheme", "App"],
        ["xcodebuild", "test", "-n", "-scheme", "App"],
        ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=iPhone 17"],
        ["xcodebuild", "test", "-destination", "platform=macOS", "-destination", "platform=iOS,id=X"],
        ["xcodebuild", "test", "-destination", "id=ABC"],
        ["xcodebuild", "test", "-sdk", "iphonesimulator"],
        ["swift", "test"],
        ["xcrun", "swift", "test"],
        ["xcodebuild", "build-for-testing", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "clean", "test-without-building", "-xctestrun", "A.xctestrun"],
        ["xcodebuild", "test-without-building", "-enumerate-tests", "-scheme", "App"],
    ])
    func leavesAlone(command: [String]) {
        #expect(!VMRoute.isCandidate(command, environment: [:]))
    }

    @Test(arguments: [["XCSLOT_DISABLE": "1"], ["XCSLOT_TICKET": "tests:3"], ["XCSLOT_HELD": "screen"]])
    func theEnvironmentLeavesItAlone(environment: [String: String]) {
        #expect(!VMRoute.isCandidate(["xcodebuild", "test", "-scheme", "App"], environment: environment))
    }

    @Test(arguments: [
        (nil, false), ("not json", false), ("[]", false), (#"{"uiTests": true}"#, false), (#"{"uiTests": {"vm": true}}"#, false),
        (#"{"uiTests": {"vm": "false"}}"#, false), (#"{"uiTests": {"vm": 0}}"#, false),
        (#"{"other": 1, "uiTests": {"vm": false}}"#, true),
        ("{ // keep UI tests here\n \"uiTests\": {\"vm\": false}, }", true),
    ] as [(String?, Bool)])
    func optOut(json: String?, expected: Bool) {
        #expect(VMRoute.optedOut(json.map { Data($0.utf8) }) == expected)
    }

    /// #1011: the environment wins, then `.percolator.json` `uiTests.screen`; anything else allows the screen.
    @Test(arguments: [
        ([:], nil, true), ([:], #"{"uiTests": {"screen": false}}"#, false), ([:], #"{"uiTests": {"screen": true}}"#, true),
        ([:], #"{"uiTests": {"screen": 0}}"#, true), ([:], "not json", true),
        (["XCSLOT_UI_SCREEN": "0"], nil, false), (["XCSLOT_UI_SCREEN": "0"], #"{"uiTests": {"screen": true}}"#, false),
        (["XCSLOT_UI_SCREEN": "1"], #"{"uiTests": {"screen": false}}"#, true),
        (["XCSLOT_UI_SCREEN": ""], #"{"uiTests": {"screen": false}}"#, false),
        (["XCSLOT_UI_SCREEN": "yes"], nil, true),
    ] as [([String: String], String?, Bool)])
    func screen(environment: [String: String], json: String?, allowed: Bool) {
        #expect(VMRoute.screenAllowed(environment: environment, project: json.map { Data($0.utf8) }) == allowed)
    }
}

@Suite(.timeLimit(.minutes(1))) struct VMRoutePlanTests {
    static let targets = [XCTestRun.Target(name: "UI", isUI: true), XCTestRun.Target(name: "Unit", isUI: false)]

    @Test(arguments: [
        ([], ["-skip-testing:UI"], ["-only-testing:UI"]),
        (["-only-testing:UI/A"], nil, ["-only-testing:UI/A"]),
        (["-only-testing", "Unit/B"], ["-only-testing:Unit/B"], nil),
        (["-only-testing:UI", "-only-testing:Unit"], ["-only-testing:Unit"], ["-only-testing:UI"]),
        (["-skip-testing:UI"], ["-skip-testing:UI"], nil),
        (["-skip-testing", "Unit"], nil, ["-only-testing:UI"]),
        (["-skip-testing:UI/A", "-skip-testing:Unit/B"], ["-skip-testing:UI", "-skip-testing:Unit/B"],
         ["-only-testing:UI", "-skip-testing:UI/A"]),
        (["-only-testing:Typo"], ["-only-testing:Typo"], nil),
        (["-retry-tests-on-failure", "-resultBundlePath", "/r", "-only-testing:UI"], nil,
         ["-only-testing:UI", "-retry-tests-on-failure"]),
    ] as [([String], [String]?, [String]?)])
    func split(arguments: [String], host: [String]?, vm: [String]?) {
        #expect(VMRoute.split(arguments, targets: Self.targets) == VMRoute.Sides(host: host, vm: vm))
    }

    @Test func aBundleOnlyOnOneSideRunsOnlyThere() {
        #expect(VMRoute.split([], targets: [Self.targets[0]]) == VMRoute.Sides(vm: ["-only-testing:UI"]))
        #expect(VMRoute.split([], targets: [Self.targets[1]]) == VMRoute.Sides(host: []))
    }

    @Test(arguments: [
        ([], true), (["-only-testing:Unit"], false), (["-only-testing:UI/A"], true), (["-skip-testing:UI"], false),
        (["-skip-testing:UI/A"], true),
    ] as [([String], Bool)])
    func worthRouting(testArguments: [String], expected: Bool) {
        let arguments = ["test", "-destination", "platform=macOS"] + testArguments
        #expect(VMRoute.worthRouting([.init(name: "UI", isMac: false)], arguments: arguments) == expected)
    }

    @Test func withoutADestinationOnlyMacTargetsAreWorthRouting() {
        #expect(VMRoute.worthRouting([.init(name: "UI", isMac: true)], arguments: ["test"]))
        #expect(!VMRoute.worthRouting([.init(name: "UI", isMac: false)], arguments: ["test"]))
        #expect(!VMRoute.worthRouting([], arguments: ["test", "-destination", "platform=macOS"]))
    }

    @Test(arguments: [
        // Newest of one scheme and plan (an older SDK's file stays behind).
        (["App_macosx27.1-arm64", "App_macosx27.2-arm64", "App_iphonesimulator27.2"], nil, "App_macosx27.2-arm64"),
        (["App_Smoke_macosx27", "App_Full_macosx27"], "Full", "App_Full_macosx27"),
        (["App_Smoke_macosx27"], nil, "App_Smoke_macosx27"),
        // Which plan, or which scheme, `xcodebuild` would take is not ours to guess.
        (["App_Smoke_macosx27", "App_Full_macosx27"], nil, nil),
        (["App_macosx27", "App_UI_macosx27"], nil, nil),
        (["Other_macosx27"], nil, nil),
    ] as [([String], String?, String?)])
    func theSchemesTestRun(names: [String], plan: String?, expected: String?) {
        let files = names.enumerated().map { index, name in
            VMRoute.TestRunFile(name: "\(name).xctestrun", modified: Date(timeIntervalSince1970: Double(index)), scheme: nil)
        }
        // Newest last in the list above, whatever its platform.
        #expect(VMRoute.schemeTestRun(files, scheme: "App", plan: plan) == expected.map { "\($0).xctestrun" })
    }

    @Test func anotherSchemesTestRunSaysSo() {
        let file = VMRoute.TestRunFile(name: "App_UI_macosx27.xctestrun", modified: .distantPast, scheme: "App_UI")
        #expect(VMRoute.schemeTestRun([file], scheme: "App", plan: nil) == nil)
    }

    @Test func theLocalBuildKeepsTheCallersSettings() {
        #expect(VMRoute.localBuildArguments(["clean", "build", "test", "-scheme", "test", "A=1"])
            == ["clean", "-scheme", "test", "A=1", "build-for-testing"])
    }

    @Test func theHostTestsRunTheBuiltProducts() {
        let build = ["clean", "test", "-scheme", "App", "-project", "A.xcodeproj", "-configuration", "Debug", "-derivedDataPath", "/d",
                     "-destination", "platform=macOS,arch=arm64", "-quiet", "CODE_SIGNING_ALLOWED=NO", "-testPlan", "P"]
        #expect(VMRoute.hostTestArguments(build, xctestrun: "/x.xctestrun", side: ["-skip-testing:UI"]) == [
            "test-without-building", "-xctestrun", "/x.xctestrun", "-derivedDataPath", "/d", "-destination",
            "platform=macOS,arch=arm64", "-quiet",
            "-skip-testing:UI",
        ])
        #expect(VMRoute.hostTestArguments(["test"], xctestrun: "/x", side: []) == [
            "test-without-building", "-xctestrun", "/x", "-destination", "platform=macOS",
        ])
    }

    @Test(arguments: [
        (0, 0, 0), (65, 0, 65), (0, 65, 65), (1, 65, 1), (65, 75, 75), (75, 124, 124), (124, 0, 124), (nil, 3, 3), (0, nil, 0),
    ] as [(Int32?, Int32?, Int32)])
    func mergedStatus(host: Int32?, vm: Int32?, expected: Int32) {
        #expect(VMRoute.mergedStatus(host: host, vm: vm) == expected)
    }
}

@Suite(.timeLimit(.minutes(1))) struct XCTestRunTests {
    private func plist(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }

    @Test func versionOne() throws {
        let data = try plist([
            "__xctestrun_metadata__": ["FormatVersion": 1],
            "Unit": ["BlueprintName": "Unit", "TestHostPath": "__TESTROOT__/Debug/App.app"],
            "UI": ["BlueprintName": "UI", "IsUITestBundle": true, "TestHostPath": "__TESTROOT__/Debug/UI-Runner.app"],
        ])
        #expect(XCTestRun.targets(data) == [.init(name: "UI", isUI: true), .init(name: "Unit", isUI: false)])
    }

    @Test func versionTwoJoinsConfigurations() throws {
        let unit: [String: Any] = ["BlueprintName": "Unit", "TestHostPath": "__TESTROOT__/Release/App.app"]
        let ui: [String: Any] = ["BlueprintName": "UI", "IsUITestBundle": true, "TestHostPath": "__TESTROOT__/Release/R.app"]
        let data = try plist([
            "__xctestrun_metadata__": ["FormatVersion": 2],
            "TestConfigurations": [["Name": "A", "TestTargets": [unit]], ["Name": "B", "TestTargets": [unit, ui]]],
        ])
        #expect(XCTestRun.targets(data) == [.init(name: "UI", isUI: true), .init(name: "Unit", isUI: false)])
    }

    @Test func aNameThatMentionsAPlatformIsStillMac() throws {
        let host = "__TESTROOT__/Debug/Log-watcher-xrayUITests-Runner.app"
        let data = try plist(["UI": ["BlueprintName": "UI", "IsUITestBundle": true, "TestHostPath": host]])
        #expect(XCTestRun.targets(data) == [.init(name: "UI", isUI: true)])
    }

    @Test func theSchemeComesFromTheMetadata() throws {
        let data = try plist(["__xctestrun_metadata__": ["ContainerInfo": ["SchemeName": "App"]]])
        #expect(XCTestRun.scheme(data) == "App")
        #expect(XCTestRun.scheme(Data("nope".utf8)) == nil)
    }

    @Test(arguments: ["Debug-iphonesimulator", "Debug-iphoneos", "Debug-appletvsimulator", "Debug-watchos", "Debug-xrsimulator"])
    func productsOfAnotherPlatformAreNotMac(folder: String) throws {
        let data = try plist(["UI": ["BlueprintName": "UI", "IsUITestBundle": true, "TestHostPath": "__TESTROOT__/\(folder)/R.app"]])
        #expect(XCTestRun.targets(data) == [.init(name: "UI", isUI: true, isMac: false)])
    }

    @Test(arguments: ["garbage", "<plist version=\"1.0\"><array/></plist>", "<plist version=\"1.0\"><dict/></plist>"])
    func anythingElseIsUnreadable(text: String) {
        #expect(XCTestRun.targets(Data(text.utf8)) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct XcodeProjectScanTests {
    private func pbxproj(sdk: String?) -> Data {
        let settings = sdk.map { "SDKROOT = \($0);" } ?? ""
        return Data("""
            // !$*UTF8*$!
            { objects = {
              P = { isa = PBXProject; buildConfigurationList = PL; };
              PL = { isa = XCConfigurationList; buildConfigurations = (PC); };
              PC = { isa = XCBuildConfiguration; buildSettings = { \(settings) }; };
              U = { isa = PBXNativeTarget; name = UI; productType = "com.apple.product-type.bundle.ui-testing"; buildConfigurationList = TL; };
              T = { isa = PBXNativeTarget; name = Unit; productType = "com.apple.product-type.bundle.unit-test"; };
              TL = { isa = XCConfigurationList; buildConfigurations = (TC); };
              TC = { isa = XCBuildConfiguration; buildSettings = { }; };
            }; rootObject = P; }
            """.utf8)
    }

    @Test(arguments: [("macosx", true), ("iphoneos", false), (nil, false)] as [(String?, Bool)])
    func pbxprojTargets(sdk: String?, isMac: Bool) {
        #expect(XcodeProjectScan.uiTargets(pbxproj(sdk: sdk)) { _ in nil } == [.init(name: "UI", isMac: isMac)])
    }

    private static let json = Data("""
        {
          "configurations": [ { "name": "Debug", "file": "Config/Project.xcconfig" }, ],
          "targets": [
            { "name": "Unit", "product-type": "bundle.unit-test" },
            { "name": "UI", "product-type": "bundle.ui-testing",
              "specialized-configurations": [ { "name": "Debug", "file": "Config/UI.xcconfig" }, ], },
          ],
        }
        """.utf8)

    @Test func jsonProjectReadsItsXcconfigs() {
        let files = [
            "Config/Project.xcconfig": "#include \"Base.xcconfig\"\n", "Config/Base.xcconfig": "SDKROOT = macosx // mac\n",
            "Config/UI.xcconfig": "PRODUCT_NAME = x\n",
        ]
        #expect(XcodeProjectScan.uiTargets(Self.json) { files[$0] } == [.init(name: "UI", isMac: true)])
    }

    @Test func aTargetsOwnSettingsWin() {
        let files = ["Config/Project.xcconfig": "SDKROOT = macosx", "Config/UI.xcconfig": "SDKROOT = iphoneos"]
        #expect(XcodeProjectScan.uiTargets(Self.json) { files[$0] } == [.init(name: "UI", isMac: false)])
    }

    @Test func anIncludeCycleEnds() {
        let files = ["Config/Project.xcconfig": "#include \"Project.xcconfig\""]
        #expect(XcodeProjectScan.uiTargets(Self.json) { files[$0] } == [.init(name: "UI", isMac: false)])
    }

    @Test(arguments: ["garbage {", "[1]", "{}"])
    func anUnreadableProject(text: String) {
        #expect(XcodeProjectScan.uiTargets(Data(text.utf8)) { _ in nil } == nil)
    }

    @Test func workspaceReferences() {
        let data = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Workspace version="1.0">
               <FileRef location="group:App/App.xcodeproj"></FileRef>
               <Group location="group:Libs" name="Libs">
                  <FileRef location="group:Lib/Lib.xcodeproj"></FileRef>
                  <FileRef location="container:Other.xcodeproj"></FileRef>
               </Group>
               <FileRef location="absolute:/tmp/Abs.xcodeproj"></FileRef>
               <FileRef location="group:Package"></FileRef>
            </Workspace>
            """.utf8)
        #expect(XcodeProjectScan.workspaceProjects(data)
            == ["App/App.xcodeproj", "Libs/Lib/Lib.xcodeproj", "Other.xcodeproj", "/tmp/Abs.xcodeproj"])
        #expect(XcodeProjectScan.workspaceProjects(Data("nope".utf8)) == nil)
    }

    /// UI tests on this screen keep the VM's 3 h cap (a full suite passes 60 min), `XCSLOT_MAX_RUN` over it; other pools
    /// take the default.
    @Test func theScreenRunGetsTheUITestCap() {
        #expect(VMRoute.hostRunCap(pool: "screen", environment: [:]) == ["--max-run", "10800"])
        #expect(VMRoute.hostRunCap(pool: "screen", environment: ["XCSLOT_MAX_RUN": "90m"]) == ["--max-run", "5400"])
        #expect(VMRoute.hostRunCap(pool: "tests", environment: [:]).isEmpty)
    }
}
