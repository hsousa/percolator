import XCTest

/// A session's Xcode override (#1067, ADR 0031) in the sidebar row's context menu: an "Xcode" submenu with Inherit (the
/// project's choice) first, then the host's installed Xcodes, and the notice that it applies to new terminals and agents.
final class SessionXcodeMenuUITests: PercolatorUITestCase {
    func testTheRowMenuOffersTheXcodeOverride() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let session = element("session-row-feature")
        XCTAssertTrue(session.waitForExistence(timeout: 20))
        session.rightClick()
        // A submenu's items read by title (macOS 27: no SwiftUI identifiers inside a submenu).
        let byID = element("session-menu-xcode")
        let xcode = byID.waitForExistence(timeout: 5) ? byID : app.menuItems["Xcode"]
        XCTAssertTrue(xcode.waitForExistence(timeout: 5), "the row's menu has no Xcode submenu")
        xcode.hover()
        let inherit = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Inherit (")).firstMatch
        XCTAssertTrue(inherit.waitForExistence(timeout: 5), "the Xcode submenu has no Inherit item")
        XCTAssertTrue(
            app.menuItems["Applies to new terminals and agents."].waitForExistence(timeout: 5)
                || app.staticTexts["Applies to new terminals and agents."].exists,
            "the Xcode submenu doesn't say when a change applies")
        // Choosing Inherit again changes nothing and closes the menu.
        inherit.click()
        XCTAssertTrue(session.waitForExistence(timeout: 5))
    }
}
