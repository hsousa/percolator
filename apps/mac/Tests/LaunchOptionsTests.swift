import Testing
@testable import Percolator_Dev

@Suite struct LaunchOptionsTests {
    @Test func parsesTheUITestingFlagsInDebug() {
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"])
        #expect(options.isUITesting)
        #expect(options.skipDaemonRegistration)
        #endif
    }

    @Test func noFlagsMeansNormalLaunch() {
        let options = LaunchOptions(arguments: ["Percolator"])
        #expect(!options.isUITesting)
        #expect(!options.skipDaemonRegistration)
    }
}
