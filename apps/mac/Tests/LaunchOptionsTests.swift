import Testing
@testable import Percolator_Dev

@Suite struct LaunchOptionsTests {
    @Test func parsesTheUITestingFlagsInDebug() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"], environment: [:])
        #expect(options.isUITesting)
        #expect(options.skipDaemonRegistration)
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
