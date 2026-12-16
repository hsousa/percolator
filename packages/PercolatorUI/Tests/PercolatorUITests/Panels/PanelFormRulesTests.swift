import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

/// `PanelFormRules` (#1420): labels, inline vs grouped.
@Suite(.timeLimit(.minutes(1))) struct PanelFormRulesTests {
    static func input(_ json: String) throws -> PanelInput {
        try PercolatorJSON.decoder().decode(PanelInput.self, from: Data(json.utf8))
    }

    @Test func aRequiredFieldsLabelGetsAStarAndSaysRequired() throws {
        let required = try Self.input(#"{"kind":"text","id":"n","label":"Name","required":true}"#)
        #expect(PanelFormRules.label(required) == "Name *")
        #expect(PanelFormRules.accessibilityLabel(required) == "Name, required")
        let plain = try Self.input(#"{"kind":"text","id":"n","label":"Name"}"#)
        #expect(PanelFormRules.label(plain) == "Name" && PanelFormRules.accessibilityLabel(plain) == "Name")
    }

    @Test func aHeaderFormIsInlineAndEveryOtherGrouped() {
        #expect(PanelFormRules.layout(inHeader: true) == .inline)
        #expect(PanelFormRules.layout(inHeader: false) == .grouped)
    }
}
