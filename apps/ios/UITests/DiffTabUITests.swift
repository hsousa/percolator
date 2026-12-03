import XCTest

/// The iOS Diff tab (#441) against a fixture daemon whose checkout has uncommitted changes: at compact width the
/// navigator is a sheet, picking a file closes it and brings that file's card on screen, and a card collapses and
/// expands from its header.
final class DiffTabUITests: PercolatorCompanionUITestCase {
    /// Folders first in the tree and the card order (`DiffTree`): the last card is `README.md`, below every file in
    /// `Sources/`, each long enough that a few fill the screen.
    private static let changed = (1 ... 6).map { "Sources/File\($0).swift" } + ["README.md"]

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired, the home session shown, its Diff tab opened from New Tab… and its cards loaded.
    private func openDiff() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], changedFiles: Self.changed))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5))
        element(app, "workspace.newTab").tap()
        let kind = element(app, "workspace.newTab.kind.diff")
        XCTAssertTrue(kind.waitForExistence(timeout: 5))
        kind.tap()
        XCTAssertTrue(element(app, "diff-cards").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(element(app, "diff-card-Sources/File1.swift").waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    func testTheNavigatorSheetScrollsToThePickedFile() async throws {
        let app = try await openDiff()
        let last = element(app, "diff-card-README.md")
        XCTAssertFalse(last.exists && last.isHittable, "README.md's card is on screen before any pick")

        element(app, "diff-navigator-toggle").tap()
        let sheet = element(app, "diff-navigator")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "diff-viewed-progress").exists)
        let pick = element(app, "diff-nav-README.md")
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        pick.tap()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "the sheet stayed up after a pick")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: last)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed, app.debugDescription)
    }

    func testTheSheetClosesWithoutAPick() async throws {
        let app = try await openDiff()
        element(app, "diff-navigator-toggle").tap()
        XCTAssertTrue(element(app, "diff-navigator").waitForExistence(timeout: 5))
        element(app, "diff-navigator-close").tap()
        XCTAssertTrue(element(app, "diff-navigator").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "diff-card-Sources/File1.swift").exists)
    }

    func testACardCollapsesAndExpandsFromItsHeader() async throws {
        let app = try await openDiff()
        let path = "Sources/File1.swift"
        let body = element(app, "diff-card-body-\(path)")
        XCTAssertTrue(body.waitForExistence(timeout: 20), app.debugDescription)
        // Compact: no Open on a collapsed card, Open beside an expanded one.
        XCTAssertTrue(element(app, "diff-card-open-\(path)").exists)

        // A tap anywhere on the header (here its middle, the file name: no button there) collapses the card.
        element(app, "diff-card-\(path)").coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), "the card's body stayed after a collapse")
        XCTAssertFalse(element(app, "diff-card-open-\(path)").exists)

        element(app, "diff-card-toggle-\(path)").tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "the card's body didn't come back")
    }

    /// Ticking Viewed collapses the card.
    func testViewedCollapsesTheCard() async throws {
        let app = try await openDiff()
        let path = "Sources/File1.swift"
        let body = element(app, "diff-card-body-\(path)")
        XCTAssertTrue(body.waitForExistence(timeout: 20), app.debugDescription)
        let viewed = element(app, "diff-card-viewed-\(path)")
        XCTAssertTrue(viewed.exists)
        viewed.tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), "a viewed card stayed expanded")
    }

    /// A long press on a card's header offers Open in Preview, Mark as Viewed and Copy Path; Mark as Viewed collapses it.
    func testTheLongPressMenuMarksACardViewed() async throws {
        let app = try await openDiff()
        let path = "Sources/File1.swift"
        let body = element(app, "diff-card-body-\(path)")
        XCTAssertTrue(body.waitForExistence(timeout: 20), app.debugDescription)
        element(app, "diff-card-\(path)").press(forDuration: 1.0)
        let mark = app.buttons["Mark as Viewed"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Open in Preview"].exists)
        XCTAssertTrue(app.buttons["Copy Path"].exists)
        mark.tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5), "Mark as Viewed left the card expanded")
    }
}
