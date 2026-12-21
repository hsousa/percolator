import Foundation
import Testing
@testable import PercolatorProtocol

/// Panel props on the wire (218, #1486, ADR 0055): the prop descriptor, which values it takes, the values saved in the host
/// settings and their keys.
@Suite(.timeLimit(.minutes(1))) struct PanelPropsWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    static let picker = PanelProp(
        name: "state", defaultValue: .string("open"), kind: .picker,
        options: [PanelOption(value: "open", title: "Open"), PanelOption(value: "all", title: "All")])

    @Test func aPropIsPinnedAndReadsTolerantly() throws {
        let prop = PanelProp(name: "prompt", defaultValue: .string("x"), kind: .textarea, ask: true, label: "Prompt", help: "h")
        #expect(try json(prop) == #"{"ask":true,"default":"x","help":"h","kind":"textarea","label":"Prompt","name":"prompt"}"#)
        #expect(try decode(PanelProp.self, json(prop)) == prop)
        #expect(try decode(PanelProp.self, json(Self.picker)) == Self.picker)
        let odd = try decode(PanelProp.self, #"{"name":"a","kind":"dial","ask":"yes","label":3,"options":7}"#)
        #expect(odd == PanelProp(name: "a", defaultValue: .null))
        #expect(prop.title == "Prompt" && odd.title == "a")
        let info = try decode(PanelInfo.self, #"{"name":"x","folder":"/f","propFields":[{"name":"a","default":1},{"kind":"text"}]}"#)
        #expect(info.propFields == [PanelProp(name: "a", defaultValue: .number(1))])
        #expect(try decode(PanelInfo.self, #"{"name":"x","folder":"/f"}"#).propFields == nil)
    }

    @Test func aValueFitsByKindAndByTheDefaultsType() {
        let toggle = PanelProp(name: "t", defaultValue: .bool(false), kind: .toggle)
        #expect(toggle.accepts(.bool(true)) && !toggle.accepts(.string("true")))
        #expect(Self.picker.accepts(.string("all")) && !Self.picker.accepts(.string("closed")) && !Self.picker.accepts(.number(1)))
        let area = PanelProp(name: "a", defaultValue: .string(""), kind: .textarea)
        #expect(area.accepts(.string("a\nb")) && !area.accepts(.number(1)))
        let number = PanelProp(name: "n", defaultValue: .number(1))
        #expect(number.accepts(.number(2.5)) && !number.accepts(.string("2")) && !number.accepts(.null))
        let any = PanelProp(name: "x", defaultValue: .null)
        #expect(any.accepts(.string("a")) && any.accepts(.array([])) && !any.accepts(.null))
        #expect(Self.picker.value(saved: .string("all")) == .string("all"))
        #expect(Self.picker.value(saved: .string("gone")) == .string("open") && Self.picker.value(saved: nil) == .string("open"))
    }

    @Test func typedTextBecomesAValueThePropTakesOrNothing() {
        let text = PanelProp(name: "s", defaultValue: .string("x"))
        #expect(text.parse("123") == .string("123") && text.parse("") == .string(""))
        let number = PanelProp(name: "n", defaultValue: .number(1))
        #expect(number.parse("2.5") == .number(2.5) && number.parse("many") == nil && number.parse("true") == nil)
        let list = PanelProp(name: "l", defaultValue: .array([]))
        #expect(list.parse("[1]") == .array([.number(1)]) && list.parse("1") == nil)
        let toggle = PanelProp(name: "t", defaultValue: .bool(false), kind: .toggle)
        #expect(toggle.parse("true") == .bool(true) && toggle.parse("yes") == nil)
        #expect(Self.picker.parse("all") == .string("all") && Self.picker.parse("closed") == nil)
        let any = PanelProp(name: "x", defaultValue: .null)
        #expect(any.parse("[1]") == .array([.number(1)]) && any.parse("not json") == .string("not json"))
        #expect(any.parse("null") == .null && list.parse("null") == nil)
        #expect(list.parse("[\u{201C}bug\u{201D}]") == .array([.string("bug")]) && text.parse("\u{201C}a\u{201D}") == .string("\u{201C}a\u{201D}"))
        #expect(PanelProp.text(of: .string("a")) == "a" && PanelProp.text(of: .number(2)) == "2" && PanelProp.text(of: .bool(true)) == "true")
    }

    @Test func aNameIsASettingsKeysLastPart() {
        for good in ["prompt", "askPrompt", "my prop", "a-b_c"] { #expect(PanelProp.isValid(name: good), "\(good)") }
        for bad in ["", "a.b", "a\n", String(repeating: "x", count: PanelProp.maxNameLength + 1)] { #expect(!PanelProp.isValid(name: bad)) }
    }

    @Test func keysBuildAndParseWithADottedPanel() throws {
        #expect(HostSettingKey.panelProp("my.prs", "state") == "panels.props.my.prs.state")
        let host = try #require(HostSettingKey.panelProp(fromKey: "panels.props.my.prs.state"))
        #expect(host.panel == "my.prs" && host.prop == "state")
        for bad in ["panels.props.", "panels.props.prs", "panels.props.prs.", "panels.props..state", "panels.every.prs.state"] {
            #expect(HostSettingKey.panelProp(fromKey: bad) == nil, "\(bad)")
        }
        let key = HostSettingKey.projectPanelProp(ProjectID(host: HostID(rawValue: "h"), local: "p1"), "my.prs", "state")
        #expect(key == "panels.project.p1.props.my.prs.state")
        let parsed = try #require(HostSettingKey.projectPanel(fromKey: key))
        #expect(parsed.project == "p1" && parsed.setting == .props)
        let tail = try #require(HostSettingKey.panelProp(fromTail: parsed.panel))
        #expect(tail.panel == "my.prs" && tail.prop == "state")
    }

    @Test func aJSONSettingValueIsPinned() throws {
        #expect(try json(HostSettingValue.json(.array([.number(1), .string("a")]))) == #"{"json":[1,"a"]}"#)
        #expect(try decode(HostSettingValue.self, #"{"json":{"a":true}}"#) == .json(.object(["a": .bool(true)])))
        #expect(throws: DecodingError.self) { try decode(HostSettingValue.self, #"{"json":1,"int":1}"#) }
    }

    @Test func savedValuesDecodeLossilyPerPanel() throws {
        let base = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true"#
        let settings = try decode(
            HostSettings.self, base + #","panelProps":{"a":{"x":1,"y":"z"},"b":3},"projectPanels":{"p1":{"props":{"a":{"x":true},"b":[]}}}}"#)
        #expect(settings.panelProps == ["a": ["x": .number(1), "y": .string("z")]])
        #expect(settings.projectPanels == ["p1": PanelOverrides(props: ["a": ["x": .bool(true)]])])
        #expect(try decode(HostSettings.self, json(settings)) == settings)
        #expect(try decode(HostSettings.self, base + #","panelProps":7}"#).panelProps == nil)
        let none = try json(decode(HostSettings.self, base + "}"))
        #expect(!none.contains("panelProps"))
        #expect(!PanelOverrides(props: ["a": ["x": .null]]).isEmpty)
    }
}
