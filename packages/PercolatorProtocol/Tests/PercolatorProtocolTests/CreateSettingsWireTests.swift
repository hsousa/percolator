import Foundation
import Testing
@testable import PercolatorProtocol

/// #866: `SessionCreateParams.settings`, the model/effort/mode New Session picked, applied before the first prompt.
@Suite(.timeLimit(.minutes(1))) struct CreateSettingsWireTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    func decode(_ json: String) throws -> SessionCreateParams {
        try PercolatorJSON.decoder().decode(SessionCreateParams.self, from: Data(json.utf8))
    }

    func encode(_ params: SessionCreateParams) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(params), as: UTF8.self)
    }

    @Test func settingsEncodeAsAnAgentSettingsObject() throws {
        let params = SessionCreateParams(
            projectID: Self.project, name: "", workspace: nil, prompt: "p", settings: AgentSettings(model: "opus", effort: "high"))
        #expect(try encode(params) == #"{"name":"","projectID":"h:p","prompt":"p","settings":{"effort":"high","model":"opus"}}"#)
        #expect(try decode(encode(params)) == params)
    }

    @Test func noSettingsAreOmitted() throws {
        let params = SessionCreateParams(projectID: Self.project, name: "n", workspace: nil)
        #expect(try encode(params) == #"{"name":"n","projectID":"h:p"}"#)
        #expect(try decode(#"{"name":"n","projectID":"h:p"}"#).settings == nil)
    }

    /// A request is strict: malformed settings fail it rather than creating a session with defaults the person didn't pick.
    @Test func malformedSettingsFailTheRequest() {
        #expect(throws: (any Error).self) { try decode(#"{"name":"n","projectID":"h:p","settings":"opus"}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"name":"n","projectID":"h:p","settings":{"model":3}}"#) }
    }
}
