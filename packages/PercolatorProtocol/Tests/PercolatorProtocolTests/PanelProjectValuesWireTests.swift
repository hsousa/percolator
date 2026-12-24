import Foundation
import Testing
@testable import PercolatorProtocol

/// #1516, protocol 222: the retired table of a project's values for host and bundled panels (228 sends none, #1565) still
/// decodes, and the rule that picks the nearest value.
@Suite(.timeLimit(.minutes(1))) struct PanelProjectValuesWireTests {
    private func decode(_ text: String) throws -> PanelOverrides {
        try PercolatorJSON.decoder().decode(PanelOverrides.self, from: Data(text.utf8))
    }

    @Test func theHostTableDecodesLossilyAndNeverDropsTheRest() throws {
        let read = try decode(#"{"every":{"a":30},"host":{"refresh":{"a":"paused","b":"nope"},"every":{"a":60,"b":"x"},"props":{"a":{"x":1},"b":3},"host":{"every":{"a":1}}}}"#)
        #expect(read == PanelOverrides(
            every: ["a": 30], host: HostPanelOverrides(refresh: ["a": .paused], every: ["a": 60], props: ["a": ["x": .number(1)]])))
        #expect(try PercolatorJSON.decoder().decode(PanelOverrides.self, from: PercolatorJSON.encoder().encode(read)) == read)
        for bad in ["3", "[]", "null", #""x""#] { #expect(try decode(#"{"every":{"a":30},"host":\#(bad)}"#) == PanelOverrides(every: ["a": 30])) }
        // From before 222, and to one: no key.
        #expect(try decode(#"{"every":{"a":30}}"#).host == nil)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(PanelOverrides(every: ["a": 30])), as: UTF8.self).contains("host"))
        #expect(PanelOverrides(host: HostPanelOverrides()).isEmpty && !PanelOverrides(host: HostPanelOverrides(every: ["a": 60])).isEmpty)
    }

    @Test func theNearestValueThatFitsWins() {
        let prop = PanelProp(name: "limit", defaultValue: .number(10))
        #expect(prop.value(nearest: [.number(1), .number(5)]) == .number(1))
        #expect(prop.value(nearest: [.string("many"), .number(5)]) == .number(5))
        #expect(prop.value(nearest: [nil, .number(5)]) == .number(5))
        #expect(prop.value(nearest: [.string("many"), .string("few")]) == .number(10))
    }
}
