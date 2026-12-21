import XCTest

extension XCUIElement {
    /// Opens every closed turn fold in this transcript (#1508): a finished turn shows its work only once opened.
    func openTurnFolds(file: StaticString = #filePath, line: UInt = #line) {
        let folds = descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'turn-fold-'"))
        XCTAssertTrue(folds.firstMatch.waitForExistence(timeout: 10), "no turn fold", file: file, line: line)
        for index in 0 ..< folds.count {
            let fold = folds.element(boundBy: index)
            guard fold.value as? String == "Collapsed" else { continue }
            fold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let open = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Expanded'"), object: fold)
            XCTAssertEqual(XCTWaiter().wait(for: [open], timeout: 10), .completed, "a turn fold didn't open", file: file, line: line)
        }
    }
}
