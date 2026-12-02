import Foundation
import PercolatorUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct LaunchOptionsTests {
    @Test func parsesTheUITestingFlagsInDebug() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"], environment: [:])
        #expect(options.isUITesting)
        #expect(options.skipDaemonRegistration)
        #endif
    }

    /// `-PercolatorUITestAttachFile <path>` (#130): Add Files… attaches that file, only in a UI-test launch.
    @Test func theAttachFileSeamNeedsAUITestLaunch() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator", "-UITesting", "-PercolatorUITestAttachFile", "/tmp/a b.png"], environment: [:])
        #expect(options.uiTestAttachFile == URL(fileURLWithPath: "/tmp/a b.png"))
        #endif
        #expect(LaunchOptions(arguments: ["Percolator", "-PercolatorUITestAttachFile", "/tmp/a.png"], environment: [:]).uiTestAttachFile == nil)
        #expect(LaunchOptions(arguments: ["Percolator", "-UITesting", "-PercolatorUITestAttachFile"], environment: [:]).uiTestAttachFile == nil)
    }

    /// `-PercolatorDarkAppearance` (#1185, marketing captures): dark whatever the system's, only in a UI-test launch.
    @Test func theDarkAppearanceSeamNeedsAUITestLaunch() {
        #if DEBUG
        #expect(LaunchOptions(arguments: ["Percolator", "-UITesting", "-PercolatorDarkAppearance"], environment: [:]).forcesDarkAppearance)
        #endif
        #expect(!LaunchOptions(arguments: ["Percolator", "-PercolatorDarkAppearance"], environment: [:]).forcesDarkAppearance)
        #expect(!LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:]).forcesDarkAppearance)
    }

    /// Only a launch whose socket is the LaunchAgent's daemon asks its rendezvous (#489).
    @Test func onlyTheAgentsOwnDaemonIsAskedForAPersonTicket() {
        #expect(LaunchOptions(arguments: ["Percolator"], environment: [:]).fetchesPersonTicket)
        #expect(LaunchOptions(arguments: ["Percolator"], environment: ["PERCOLATOR_HOME": ""]).fetchesPersonTicket)
        #expect(!LaunchOptions(arguments: ["Percolator"], environment: ["PERCOLATOR_HOME": "/tmp/h"]).fetchesPersonTicket)
        #if DEBUG
        #expect(!LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:]).fetchesPersonTicket)
        #expect(!LaunchOptions(arguments: ["Percolator", "-SkipDaemonRegistration"], environment: [:]).fetchesPersonTicket)
        #expect(!LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]).fetchesPersonTicket)
        #endif
    }

    @Test func noFlagsMeansNormalLaunch() {
        let options = LaunchOptions(arguments: ["Percolator"], environment: [:])
        #expect(!options.isUITesting)
        #expect(!options.skipDaemonRegistration)
        #expect(!options.isUnitTesting)
        #expect(options.registersDaemon)
        #expect(options.connectsToDaemon)
    }

    @Test func aHostedUnitTestRunNeitherRegistersNorConnects() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"])
        #expect(options.isUnitTesting)
        #expect(!options.registersDaemon)
        #expect(!options.connectsToDaemon)
        #endif
    }

    /// A hosted unit-test run opens no window, restored or new (#883); a normal and a UI-test launch do.
    @Test func onlyAHostedUnitTestRunOpensNoWindow() {
        #expect(LaunchOptions(arguments: ["Percolator"], environment: [:]).opensWindows)
        #if DEBUG
        #expect(!LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]).opensWindows)
        #expect(LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]).opensWindows)
        #endif
    }

    @Test func aUITestLaunchStillConnectsToItsHarnessDaemon() {
        #if DEBUG
        let options = LaunchOptions(
            arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"],
            environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]
        )
        #expect(!options.isUnitTesting)
        #expect(options.connectsToDaemon)
        #expect(!options.registersDaemon)
        #endif
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SpeechChoiceTests {
    /// Runs `body` with a throwaway defaults suite, removed afterwards.
    private func withDefaults<T>(seconds: Double?, _ body: (UserDefaults) -> T) -> T {
        let name = "SpeechChoiceTests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        if let seconds { suite.set(seconds, forKey: "PercolatorSpeechSeconds") }
        return body(suite)
    }

    private func choice(_ options: LaunchOptions, seconds: Double?) -> AppModel.SpeechChoice {
        withDefaults(seconds: seconds) { AppModel.speechChoice(options: options, defaults: $0) }
    }

    private let uiTesting = LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:])

    @Test func uiTestingIsSilentAndNeverFinishesByDefault() {
        #if DEBUG
        #expect(choice(uiTesting, seconds: nil) == .silent(finishAfter: nil))
        #endif
    }

    @Test func uiTestingReadsTheSpeechSecondsDefault() {
        #if DEBUG
        #expect(choice(uiTesting, seconds: 2) == .silent(finishAfter: .seconds(2)))
        #expect(choice(uiTesting, seconds: 0) == .silent(finishAfter: nil))
        #endif
    }

    @Test func aHostedUnitTestRunIsSilent() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"])
        #expect(choice(options, seconds: nil) == .silent(finishAfter: nil))
        #endif
    }

    @Test func aNormalLaunchSpeaksThroughTheSystem() {
        let options = LaunchOptions(arguments: ["Percolator"], environment: [:])
        #expect(choice(options, seconds: 3) == .system)
    }

    @Test func theSynthesizerFollowsTheChoice() {
        #expect(AppModel.makeSynthesizer(for: .silent(finishAfter: nil)) is SilentSpeechSynthesizer)
        #expect(AppModel.makeSynthesizer(for: .silent(finishAfter: .seconds(1))) is SilentSpeechSynthesizer)
        #expect(AppModel.makeSynthesizer(for: .system) is SystemSpeechSynthesizer)
    }

    @Test func theModelOwnsOneReader() {
        let model = AppModel()
        #expect(model.messageReader.speakingRowID == nil)
    }

    @Test func quittingStopsReadingAloud() {
        let model = AppModel()
        model.messageReader.read(rowID: "m#0", markdown: "Hello there.")
        #expect(model.messageReader.speakingRowID == "m#0")
        model.willTerminate()
        #expect(model.messageReader.speakingRowID == nil)
        #expect(model.isTerminating)
    }
}
