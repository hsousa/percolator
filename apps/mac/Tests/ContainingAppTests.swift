import Foundation
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct ContainingAppTests {
    @Test func theHelperOpensTheAppThatHoldsIt() {
        let helper = URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers/Percolator Menu.app", isDirectory: true)
        #expect(ContainingApp.url(ofHelper: helper)?.path == "/Applications/Percolator.app")
    }

    @Test func aPathWithDotsResolvesToTheRealApp() {
        let helper = URL(
            fileURLWithPath: "/Applications/Percolator.app/Contents/MacOS/../Helpers/Percolator Menu.app", isDirectory: true
        )
        #expect(ContainingApp.url(ofHelper: helper)?.path == "/Applications/Percolator.app")
    }

    @Test(arguments: [
        "/Applications/Percolator Menu.app", "/tmp/Contents/Helpers/Percolator Menu.app",
        "/Applications/Percolator.app/Contents/MacOS/Percolator Menu.app", "/",
        "/Applications/Percolator.app/Helpers/Percolator Menu.app",
    ])
    func aHelperOutsideAnAppHasNone(path: String) {
        #expect(ContainingApp.url(ofHelper: URL(fileURLWithPath: path, isDirectory: true)) == nil)
    }

    @Test func theUnitTestHostIsNotAHelper() {
        // The tests run hosted by the app itself, which is not inside another app's Contents/Helpers.
        #expect(ContainingApp.url(ofHelper: Bundle.main.bundleURL) == nil)
    }
}
