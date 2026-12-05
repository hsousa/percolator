import Testing
import UIKit
@testable import PercolatorCompanion

/// The agent tab's lease follows its view in and out of a window (#1194), never SwiftUI's unpaired appear/disappear.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WindowAttachmentTests {
    @Test func reportsEachJoinAndLeaveOnce() throws {
        // The host app's scene: a window made with no scene is deprecated.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIView()
        let probe = WindowAttachment.Probe()
        var reports: [Bool] = []
        probe.changed = { reports.append($0) }

        host.addSubview(probe)
        #expect(reports.isEmpty, "not in a window yet")
        window.addSubview(host)
        #expect(reports == [true])
        #expect(probe.isAttached)

        // Moved within the window: still attached, nothing new.
        let other = UIView()
        window.addSubview(other)
        other.addSubview(probe)
        #expect(reports == [true])

        probe.removeFromSuperview()
        #expect(reports == [true, false])
        #expect(!probe.isAttached)

        // Back on screen (the stray disappear's case: a view that comes back takes its lease again).
        host.addSubview(probe)
        #expect(reports == [true, false, true])
    }
}
