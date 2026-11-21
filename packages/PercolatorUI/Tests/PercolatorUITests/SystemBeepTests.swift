#if os(macOS)
import Testing

@testable import PercolatorUI

/// A test run plays no beep (#883).
@Suite(.timeLimit(.minutes(1))) struct SystemBeepTests {
    @Test func thisTestProcessIsSilent() {
        #expect(SystemBeep.isSilent)
    }

    @Test func aLoadedTestBundleMakesATestProcess() {
        #expect(SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/Applications/Percolator.app", "/tmp/Build/PercolatorUITests.xctest"]))
        #expect(SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/tmp/Percolator Dev.app/Contents/PlugIns/PercolatorMacTests.xctest/"]))
        #expect(SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/Applications/Xcode.app/Contents/Developer/Library/Frameworks/XCTest.framework"]))
        #expect(SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/usr/lib/swift/Frameworks/Testing.framework"]))
    }

    /// An app-hosted run is a test process from launch, before XCTest injects its bundle.
    @Test func aHostedRunIsATestProcessBeforeItsBundleLoads() {
        #expect(SystemBeep.isTestProcess(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"], bundlePaths: []))
    }

    @Test func anAppWithoutOneBeeps() {
        #expect(!SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/Applications/Percolator.app"]))
        #expect(!SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/Applications/xctest notes.app", "/tmp/a.xctestplan"]))
        #expect(!SystemBeep.isTestProcess(environment: [:], bundlePaths: ["/System/Library/Frameworks/AppKit.framework", "/tmp/MyTesting.framework"]))
        #expect(!SystemBeep.isTestProcess(environment: ["XCTestConfigurationFilePath": ""], bundlePaths: []))
        #expect(!SystemBeep.isTestProcess(environment: [:], bundlePaths: []))
    }
}
#endif
