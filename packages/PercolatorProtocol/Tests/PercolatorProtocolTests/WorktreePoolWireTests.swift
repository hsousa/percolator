import Foundation
import Testing
@testable import PercolatorProtocol

/// #750: the worktree pool's settings keys, their value kinds, `project.emptyWorktreePool` and `Project.worktreePool`.
@Suite(.timeLimit(.minutes(1))) struct WorktreePoolWireTests {
    static let projectID = ProjectID(host: HostID(rawValue: "h"), local: "p")

    func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func theKeysAreTheDottedConfigKeys() {
        #expect(ProjectSettingKey.reuseWorktrees.rawValue == "worktrees.reuse.enabled")
        #expect(ProjectSettingKey.poolMaxFree.rawValue == "worktrees.reuse.maxFree")
        #expect(ProjectSettingKey.poolIdleDays.rawValue == "worktrees.reuse.idleDays")
        #expect(ProjectSettingKey.poolWipe.rawValue == "worktrees.reuse.wipe")
    }

    @Test func newValueKindsRoundTripAsPlainJSON() throws {
        let cases: [(ProjectSettingValue, String)] = [
            (.bool(false), "false"), (.int(4), "4"), (.strings(["*.profraw", "a"]), #"["*.profraw","a"]"#), (.strings([]), "[]"),
            (.string("x"), #""x""#), (.icon(.symbol("star")), #"{"symbol":"star"}"#),
        ]
        for (value, text) in cases {
            #expect(try json(value) == text)
            #expect(try decode(ProjectSettingValue.self, text) == value)
        }
    }

    @Test func accessorsReadOnlyTheirOwnKind() {
        #expect(ProjectSettingValue.bool(true).boolValue == true && ProjectSettingValue.bool(true).intValue == nil)
        #expect(ProjectSettingValue.int(3).intValue == 3 && ProjectSettingValue.int(3).boolValue == nil)
        #expect(ProjectSettingValue.strings(["a"]).stringsValue == ["a"] && ProjectSettingValue.strings(["a"]).stringValue == nil)
        #expect(ProjectSettingValue.string("1").intValue == nil)
    }

    @Test func aListWithANonStringOrAFractionFailsToDecode() {
        #expect(throws: DecodingError.self) { try decode(ProjectSettingValue.self, "[1]") }
        #expect(throws: DecodingError.self) { try decode(ProjectSettingValue.self, "1.5") }
    }

    @Test func anEntryWithANewKindsValueIsKeptAndAnUnknownShapeReadsUnset() throws {
        let entry = try decode(ProjectSettingEntry.self, #"{"user":3,"shared":{"weird":1},"inherited":true}"#)
        #expect(entry.user == .int(3) && entry.shared == nil && entry.inherited == .bool(true))
    }

    @Test func theUserFallbackNeverHoldsPoolKeys() {
        var settings = ProjectUserSettings()
        for key: ProjectSettingKey in [.reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe] {
            settings[key] = .int(1)
            #expect(settings[key] == nil)
        }
        #expect(settings.isEmpty)
    }

    @Test func theRequestAndAnswerArePinnedByGoldenJSON() throws {
        let request = Envelope.request(id: 3, .projectEmptyWorktreePool(ProjectTarget(projectID: Self.projectID)))
        let requestJSON = #"{"id":3,"method":"project.emptyWorktreePool","params":{"projectID":"h:p"},"type":"req"}"#
        #expect(try json(request) == requestJSON)
        #expect(try decode(Envelope.self, requestJSON) == request)
        let response = Envelope.response(id: 3, .worktreePool(WorktreePoolCounts(free: 0, held: 2)))
        let responseJSON = #"{"id":3,"ok":true,"result":{"kind":"worktreePool","value":{"free":0,"held":2}},"type":"res"}"#
        #expect(try json(response) == responseJSON)
        #expect(try decode(Envelope.self, responseJSON) == response)
    }

    @Test func theProjectCarriesCountsOnTheWireButNeverInItsFile() throws {
        var project = Project(id: Self.projectID, name: "P", path: "/p", isGitRepository: true)
        project.worktreePool = WorktreePoolCounts(free: 1, held: 2)
        let wire = try json(project)
        #expect(wire.contains(#""worktreePool":{"free":1,"held":2}"#))
        #expect(try decode(Project.self, wire).worktreePool == WorktreePoolCounts(free: 1, held: 2))
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        let file = String(decoding: try encoder.encode(project), as: UTF8.self)
        #expect(!file.contains("worktreePool"))
    }

    @Test func malformedOrMissingCountsReadNil() throws {
        let base = #""id":"h:p","isGitRepository":true,"name":"P","path":"\/p""#
        #expect(try decode(Project.self, "{\(base)}").worktreePool == nil)
        #expect(try decode(Project.self, #"{\#(base),"worktreePool":{"free":"x"}}"#).worktreePool == nil)
        #expect(try decode(Project.self, #"{\#(base),"worktreePool":{"free":-1,"held":0}}"#).worktreePool == nil)
    }
}
