import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private struct Gone: Error {}

/// A descriptor that answers the live read (`screenProperties` -> `screenID` / `uiOrientation`, both unsigned int) the way
/// CoreSimulator's does; a plain `NSObject` raises "unrecognized selector", which kills the test process.
private final class FakeProperties: NSObject {
    @objc func screenID() -> UInt32 { 1 }
    @objc func uiOrientation() -> UInt32 { 3 }
}

private final class FakeDescriptor: NSObject {
    private let properties = FakeProperties()
    @objc func screenProperties() -> FakeProperties { properties }
}

private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Bool]
    private var count = 0
    init(_ results: [Bool]) { self.results = results }
    var enumerations: Int { lock.withLock { count } }
    func next() throws -> [IOSurfaceFoldScreens.Entry] {
        try lock.withLock {
            count += 1
            guard !results.isEmpty, results.removeFirst() else { throw Gone() }
            return [(FoldCoreTests.cover, FakeDescriptor(), NSObject())]
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct FoldScreensLookTests {
    private func provider(_ script: Script) -> IOSurfaceFoldScreens {
        IOSurfaceFoldScreens(udid: "6F1D2B3A-0000-4000-8000-000000000001", developerDir: { "/dev" }, enumerate: { try script.next() })
    }

    @Test func aFailedEnumerationLeavesNoStaleLook() throws {
        let script = Script([true, false, false])
        let screens = provider(script)
        #expect(try screens.screens().map(\.id) == [FoldCoreTests.cover.id])
        #expect(throws: Gone.self) { try screens.screens() }
        let before = script.enumerations
        // Nothing cached: both reads re-enumerate (and fail) instead of answering from the first look.
        #expect(screens.orientation(of: FoldCoreTests.cover) == nil)
        #expect(throws: Gone.self) { try screens.brightness(of: FoldCoreTests.cover) }
        #expect(script.enumerations == before + 2)
    }

    @Test func aGoodLookIsReusedWithoutEnumeratingAgain() throws {
        let script = Script([true, true])
        let screens = provider(script)
        _ = try screens.screens()
        #expect(screens.orientation(of: FoldCoreTests.cover) == .landscapeRight)   // uiOrientation 3
        #expect(script.enumerations == 1)
    }
}
