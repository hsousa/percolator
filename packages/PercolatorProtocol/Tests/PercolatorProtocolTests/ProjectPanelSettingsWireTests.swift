import Foundation
import Testing
@testable import PercolatorProtocol

/// #1565 (ADR 0058), protocol 228: a project's panel settings, layered, and the request that changes one.
@Suite(.timeLimit(.minutes(1))) struct ProjectPanelSettingsWireTests {
    private static let project = ProjectID(host: HostID(rawValue: "h"), local: "p1")

    private func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(json.utf8)) }

    @Test func theRequestIsPinned() throws {
        let params = SetPanelSettingParams(projectID: Self.project, panel: "my.prs", field: .prop("repo"), user: .json(.string("a")), shared: .unset)
        let request = Request.projectSetPanelSetting(params)
        #expect(request.method == "project.setPanelSetting")
        #expect(try json(params) == #"{"field":"props.repo","panel":"my.prs","projectID":"h:p1","shared":{"unset":true},"user":{"json":"a"}}"#)
        #expect(try decode(SetPanelSettingParams.self, json(params)) == params)
        let envelope = Envelope.request(id: 1, request)
        #expect(try decode(Envelope.self, json(envelope)) == envelope)
        #expect(!ProtocolFeature.isSupported(method: request.method, byPeer: 227))
        #expect(ProtocolFeature.isSupported(method: request.method, byPeer: ProtocolVersion.projectPanelSettings))
    }

    @Test func anUnknownFieldFailsTheRequest() throws {
        for bad in ["often", "props.", "props", "", "host.every"] {
            #expect(PanelSettingField(rawValue: bad) == nil, "\(bad)")
            #expect(throws: DecodingError.self) { try decode(SetPanelSettingParams.self, #"{"field":"\#(bad)","panel":"a","projectID":"h:p1"}"#) }
        }
        for field in [PanelSettingField.refresh, .every, .prop("a b")] { #expect(PanelSettingField(rawValue: field.rawValue) == field) }
    }

    @Test func layersDecodeLossilyAndNeverReadAsInForceByMistake() throws {
        let text = #"""
        {"entries":{},"localFileTracked":false,"sharedAvailable":true,"panels":{
          "a":{"user":{"refresh":"nope","every":30,"props":3},"shared":{"refresh":"paused"},"sharedApplied":"x"},"b":7,"c":{"shared":[]}}}
        """#
        let settings = try decode(ProjectSettings.self, text)
        #expect(settings.panels?["a"] == PanelSettingLayers(user: PanelSettings(every: 30), shared: PanelSettings(refresh: .paused), sharedApplied: false))
        #expect(settings.panels?.keys.sorted() == ["a", "c"] && settings.panels?["c"]?.isEmpty == true)
        #expect(try decode(ProjectSettings.self, json(settings)) == settings)
        #expect(try decode(ProjectSettings.self, #"{"entries":{},"panels":3}"#).panels == nil)
        // To and from a peer before 228: no key.
        #expect(try !json(ProjectSettings()).contains("panels"))
        #expect(try decode(ProjectSettings.self, #"{"entries":{}}"#).panels == nil)
    }

    @Test func aNonGitProjectKeepsItsPanelsWithItsOwnSettings() throws {
        let stored = ProjectUserSettings(tint: "#112233", panels: ["prs": PanelSettings(every: 60)])
        #expect(try decode(ProjectUserSettings.self, json(stored)) == stored)
        #expect(!ProjectUserSettings(panels: ["prs": PanelSettings(every: 60)]).isEmpty && ProjectUserSettings(panels: [:]).isEmpty)
        let lossy = try decode(ProjectUserSettings.self, #"{"tint":"x","panels":{"a":{"every":"x"},"b":3,"c":{"every":5}}}"#)
        #expect(lossy.tint == "x" && lossy.panels == ["c": PanelSettings(every: 5)])
        #expect(try !json(ProjectUserSettings(tint: "x")).contains("panels"))
    }

    @Test func thePersonsValuesComeFirstAndUnapprovedPropsStepAside() {
        let user = PanelSettings(refresh: .always, props: ["a": .number(1)])
        let shared = PanelSettings(every: 60, props: ["a": .number(2)])
        #expect(PanelSettingLayers(user: user, shared: shared).inForce == [user, shared])
        let waiting = PanelSettingLayers(user: user, userApplied: false, shared: shared, sharedApplied: false)
        #expect(waiting.inForce == [PanelSettings(refresh: .always), PanelSettings(every: 60)])
        #expect(PanelSettingLayers().inForce.isEmpty && PanelSettingLayers(user: PanelSettings()).isEmpty)
    }

    @Test func mergingGoesMemberByMemberAndPropByProp() {
        let base = PanelSettings(refresh: .paused, every: 30, props: ["a": .number(1), "b": .number(2)])
        let merged = base.merging(PanelSettings(every: 60, props: ["b": .number(3)]))
        #expect(merged == PanelSettings(refresh: .paused, every: 60, props: ["a": .number(1), "b": .number(3)]))
        #expect(PanelSettings().merging(PanelSettings()).isEmpty)
    }

    /// JSON5 config files can hold numbers JSON can't: such a prop is dropped, so an answer always encodes.
    @Test func aPropNoAnswerCanCarryIsDropped() throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let text = #"{"every":60,"props":{"a":Infinity,"b":[1,{"c":NaN}],"n":null,"o":{"x":[true,"y",2]}}}"#
        let read = try decoder.decode(PanelSettings.self, from: Data(text.utf8))
        #expect(read == PanelSettings(every: 60, props: ["n": .null, "o": .object(["x": .array([.bool(true), .string("y"), .number(2)])])]))
        #expect(try PercolatorJSON.decoder().decode(PanelSettings.self, from: PercolatorJSON.encoder().encode(read)) == read)
    }
}
