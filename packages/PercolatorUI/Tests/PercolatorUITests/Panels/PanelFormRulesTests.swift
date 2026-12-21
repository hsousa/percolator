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

    /// #1502: the keyboard goes to the first field typed in, past pickers and disabled ones.
    @Test func aFormTakesTheKeyboardInItsFirstTypedField() throws {
        func form(_ fields: String) throws -> PanelForm {
            try PercolatorJSON.decoder().decode(
                PanelForm.self, from: Data(#"{"id":"f","fields":[\#(fields)],"submit":{"title":"Go","action":{"verb":"callback","id":"go"}}}"#.utf8))
        }
        let toggle = #"{"kind":"toggle","id":"t","label":"T"}"#
        let disabled = #"{"kind":"text","id":"d","label":"D","disabled":true}"#
        #expect(try PanelFormRules.firstTypedField(form("\(toggle),\(disabled),{\"kind\":\"textarea\",\"id\":\"a\",\"label\":\"A\"}")) == "a")
        #expect(try PanelFormRules.firstTypedField(form("\(toggle),\(disabled)")) == nil)
    }

    @Test func aHeaderFormIsInlineAndEveryOtherGrouped() {
        #expect(PanelFormRules.layout(inHeader: true) == .inline)
        #expect(PanelFormRules.layout(inHeader: false) == .grouped)
    }
}
