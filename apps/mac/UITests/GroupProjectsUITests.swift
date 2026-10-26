import XCTest

final class GroupProjectsUITests: PercolatorUITestCase {
    private let names = ["zeta", "alpha", "mid"]

    /// The project names in the order the sidebar lists them (top to bottom).
    private func projectOrder() -> [String] {
        names
            .map { (name: $0, y: element("project-header-\($0)").frame.minY) }
            .sorted { $0.y < $1.y }
            .map(\.name)
    }

    /// The full parent path in every group header's identifier, top to bottom (one entry per identifier).
    private func groupHeaderPaths() -> [String] {
        let prefix = "group-header-"
        let query = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        var seen = Set<String>()
        return query.allElementsBoundByIndex
            .sorted { $0.frame.minY < $1.frame.minY }
            .map(\.identifier)
            .filter { seen.insert($0).inserted }
            .map { String($0.dropFirst(prefix.count)) }
    }

    /// The last path component of every group header on screen, top to bottom.
    private func groupHeaders() -> [String] {
        groupHeaderPaths().map { $0.split(separator: "/").last.map(String.init) ?? $0 }
    }

    /// The daemon may resolve symlinks (`/var` is `/private/var`), so compare resolved paths.
    private func resolved(_ path: String) -> String { URL(filePath: path).resolvingSymlinksInPath().path }

    private func wait(_ expected: [String], of read: @escaping () -> [String], file: StaticString = #filePath, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in read() == expected }, object: nil)
        _ = XCTWaiter().wait(for: [matches], timeout: 10)
        XCTAssertEqual(read(), expected, file: file, line: line)
    }

    private func waitForHeaders() {
        for name in names {
            XCTAssertTrue(element("project-header-\(name)").waitForExistence(timeout: 20))
        }
    }

    private func toggle() {
        let item = element("group-by-folder")
        XCTAssertTrue(item.waitForExistence(timeout: 10), "group-by-folder not exposed")
        item.click()
    }

    func testGroupingByFolderShowsHeadersAndSurvivesARestart() async throws {
        // Two parent folders under the test home: work/{zeta, alpha} and play/mid.
        _ = try await daemon.seed(projectName: "zeta", parent: "work")
        _ = try await daemon.seed(projectName: "alpha", parent: "work")
        _ = try await daemon.seed(projectName: "mid", parent: "play")
        launchApp()
        waitForHeaders()

        // Default: one flat list in name order, no headers.
        wait(["alpha", "mid", "zeta"], of: projectOrder)
        XCTAssertEqual(groupHeaders(), [])

        // On: headers appear and the projects follow their folders (play before work).
        toggle()
        wait(["play", "work"], of: groupHeaders)
        wait(["mid", "alpha", "zeta"], of: projectOrder)
        XCTAssertEqual(
            groupHeaderPaths().map(resolved),
            ["play", "work"].map { resolved(daemon.home.appending(path: $0, directoryHint: .isDirectory).path) }
        )

        // Off again: flat, no headers.
        toggle()
        wait([], of: groupHeaders)
        wait(["alpha", "mid", "zeta"], of: projectOrder)

        // The daemon persisted the choice: a restarted daemon (same home) and a fresh app run still group.
        toggle()
        wait(["play", "work"], of: groupHeaders)
        app.terminate()
        daemon.kill()
        try await daemon.start()
        launchApp()
        waitForHeaders()
        wait(["play", "work"], of: groupHeaders)
        wait(["mid", "alpha", "zeta"], of: projectOrder)
    }
}
