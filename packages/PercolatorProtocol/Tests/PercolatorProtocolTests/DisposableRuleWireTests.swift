import Foundation
import Testing
@testable import PercolatorProtocol

/// 270 (#1730): `disk.disposable` as a project setting, and the check of a rule list.
@Suite(.timeLimit(.minutes(1))) struct DisposableRuleWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    @Test func theKeyIsGitOnlyAndNeverInUserSettings() {
        let key = ProjectSettingKey.disposable
        #expect(key.rawValue == "disk.disposable" && key.isGitOnly && !key.isCommand && !key.isLandingKey)
        var user = ProjectUserSettings()
        user[key] = .rules([DisposableRule(glob: "a/*", keep: 1)])
        #expect(user.isEmpty && user[key] == nil)
    }

    @Test func rulesGoldenRoundTrip() throws {
        let value = ProjectSettingValue.disposableRules([
            DisposableRule(glob: "out/*", keep: 3), DisposableRule(glob: "tmp/*", olderThanDays: 2), DisposableRule(glob: "x", keep: 0, olderThanDays: 1),
        ])
        #expect(try json(value) == #"[{"glob":"out/*","keep":3},{"glob":"tmp/*","olderThanDays":2},{"glob":"x","keep":0,"olderThanDays":1}]"#)
        #expect(try decode(ProjectSettingValue.self, json(value)) == value)
        #expect(value.rulesValue?.count == 3 && value.stringsValue == nil)
        let change = SettingChange.set(value)
        #expect(try decode(SettingChange.self, json(change)) == change)
    }

    /// `[]` is one value whichever list it is, so a decoded entry equals the one sent.
    @Test func anEmptyListRoundTripsToAnEqualValue() throws {
        let empty = ProjectSettingValue.disposableRules([])
        #expect(try json(empty) == "[]")
        #expect(try decode(ProjectSettingValue.self, "[]") == empty)
        #expect(empty.rulesValue == [])
        #expect(ProjectSettingValue.strings(["a"]).rulesValue == nil && ProjectSettingValue.int(1).rulesValue == nil)
    }

    /// A malformed change fails the request instead of writing something else; a published entry reads as unset.
    @Test(arguments: [#"[{"keep":1}]"#, #"[{"glob":"a","keep":"1"}]"#, #"[{"glob":"a","keep":1.5}]"#, #"[{"glob":"a","keep":1},"b"]"#])
    func malformedRules(_ raw: String) throws {
        #expect(throws: (any Error).self) { try decode(SettingChange.self, #"{"set":\#(raw)}"#) }
        #expect(try decode(ProjectSettingEntry.self, #"{"shared":\#(raw)}"#) == ProjectSettingEntry())
    }

    /// The daemon's own flag never travels: a peer can't send a rule that passes for a built-in one.
    @Test func builtInIsNeverCoded() throws {
        var rule = DisposableRule(glob: "a", keep: 1)
        rule.builtIn = true
        #expect(try json(rule) == #"{"glob":"a","keep":1}"#)
        #expect(try !decode(DisposableRule.self, #"{"glob":"a","keep":1,"builtIn":true}"#).builtIn)
    }

    @Test func aListsRefusalNamesItsFirstBadRule() {
        let good = DisposableRule(glob: "a/*", keep: 1)
        #expect(DisposableRule.refusal(of: []) == nil)
        #expect(DisposableRule.refusal(of: Array(repeating: good, count: DisposableRule.maxRules)) == nil)
        #expect(DisposableRule.refusal(of: Array(repeating: good, count: DisposableRule.maxRules + 1)) == "takes at most 32 rules, not 33")
        #expect(DisposableRule.refusal(of: [good, DisposableRule(glob: "../up", keep: 1), DisposableRule(glob: "/")])
            == #"rule 2 "../up" climbs out with "..""#)
        #expect(DisposableRule.refusal(of: [DisposableRule(glob: "all/*")]) == #"rule 1 "all/*" needs keep or olderThanDays"#)
        #expect(DisposableRule(glob: "all/*", keep: 0, olderThanDays: 0).check() == .failure(.deletesEverything))
    }
}
