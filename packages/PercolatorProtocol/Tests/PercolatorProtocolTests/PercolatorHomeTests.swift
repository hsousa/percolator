import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PercolatorHomeTests {
    static let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    @Test func debugAndReleaseBuildsUseDifferentFolders() {
        #expect(PercolatorHome.root(environment: [:], homeDirectory: Self.home, debug: false).path == "/Users/me/.percolator")
        #expect(PercolatorHome.root(environment: [:], homeDirectory: Self.home, debug: true).path == "/Users/me/.percolator-dev")
    }

    @Test func theOverrideWinsInBothAndAnEmptyOneIsIgnored() {
        for debug in [false, true] {
            #expect(PercolatorHome.root(environment: ["PERCOLATOR_HOME": "/tmp/p"], homeDirectory: Self.home, debug: debug).path == "/tmp/p")
            #expect(PercolatorHome.root(environment: ["PERCOLATOR_HOME": ""], homeDirectory: Self.home, debug: debug).lastPathComponent
                == (debug ? ".percolator-dev" : ".percolator"))
        }
    }

    @Test func thisTestBuildIsADebugBuildSoItDefaultsToTheDevFolder() {
        #expect(PercolatorHome.isDebugBuild)
        #expect(PercolatorHome.root(environment: [:]).lastPathComponent == ".percolator-dev")
    }

    @Test func socketLivesDirectlyUnderTheRoot() {
        let root = URL(fileURLWithPath: "/tmp/p", isDirectory: true)
        #expect(PercolatorHome.socket(root: root).path == "/tmp/p/daemon.sock")
        #expect(PercolatorHome.socketFileName == "daemon.sock")
    }
}
