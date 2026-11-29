import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct UITestsScreenPickerModelTests {
    @Test func offersTheDefaultThenMayThenNever() {
        let model = UITestsScreenPickerModel(choice: nil)
        #expect(model.options.map(\.choice) == [nil, true, false])
        #expect(model.options.map(\.title) == ["Default (agents: VM only)", "May use this screen", "Never on this screen"])
        // Every option's id differs (the picker's ForEach), whatever its choice.
        #expect(Set(model.options.map(\.id)).count == 3)
    }

    @Test(arguments: [nil, true, false] as [Bool?])
    func theStoredChoiceIsTheSelection(choice: Bool?) {
        #expect(UITestsScreenPickerModel(choice: choice).selection == choice)
    }

    @Test func theTitleAndNoticeNameTheChoice() {
        #expect(UITestsScreenPickerModel.title == "UI tests without a VM")
        #expect(UITestsScreenPickerModel.notice.contains("new agents and terminals"))
    }
}
