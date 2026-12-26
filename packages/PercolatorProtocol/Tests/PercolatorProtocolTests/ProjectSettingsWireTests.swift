import Foundation
import Testing

@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ProjectSettingsWireTests {
    private static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func settingChangeShapes() throws {
        #expect(try json(SettingChange.set(.string("#112233"))) == ##"{"set":"#112233"}"##)
        #expect(try json(SettingChange.remove) == #"{"remove":true}"#)
        #expect(try json(SettingChange.set(.icon(.symbol("star")))) == #"{"set":{"symbol":"star"}}"#)
        #expect(try decode(SettingChange.self, #"{"set":"x"}"#) == .set(.string("x")))
        #expect(try decode(SettingChange.self, #"{"remove":true}"#) == .remove)
    }

    @Test func settingChangeRejectsAmbiguousOrEmpty() {
        #expect(throws: DecodingError.self) { try decode(SettingChange.self, "{}") }
        #expect(throws: DecodingError.self) { try decode(SettingChange.self, #"{"set":"x","remove":true}"#) }
        #expect(throws: DecodingError.self) { try decode(SettingChange.self, #"{"remove":false}"#) }
    }

    @Test func iconShapesAndHostileInput() throws {
        #expect(try json(ProjectIcon.symbol("star")) == #"{"symbol":"star"}"#)
        #expect(try json(ProjectIcon.emoji("🚀")) == #"{"emoji":"🚀"}"#)
        #expect(try decode(ProjectIcon.self, #"{"emoji":"🚀"}"#) == .emoji("🚀"))
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, #"{"symbol":"a","emoji":"🚀"}"#) }
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, #"{"emoji":"🚀","image":"b"}"#) }
        #expect(try json(ProjectIcon.image("a/b.png")) == #"{"image":"a/b.png"}"#)
        #expect(try decode(ProjectIcon.self, #"{"image":"i.svg"}"#) == .image("i.svg"))
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, #"{"symbol":"a","image":"b"}"#) }
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, "{}") }
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, #"{"other":"a"}"#) }
    }

    @Test func resolvedIconOnSettings() throws {
        let older = try decode(ProjectSettings.self, #"{"entries":{},"sharedAvailable":true,"localFileTracked":false}"#)
        #expect(older.resolvedIcon == nil)
        for resolved in [ResolvedProjectIcon.symbol("star"), .emoji("🚀"), .image(path: "a/b.png", token: "t1")] {
            let settings = ProjectSettings(sharedAvailable: true, resolvedIcon: resolved)
            #expect(try roundTrip(settings) == settings)
            #expect(try roundTrip(settings).resolvedIcon == resolved)
        }
        #expect(try json(ResolvedProjectIcon.symbol("s")) == #"{"symbol":"s"}"#)
        #expect(try json(ResolvedProjectIcon.emoji("🚀")) == #"{"emoji":"🚀"}"#)
        #expect(try json(ResolvedProjectIcon.image(path: "p.png", token: "t")) == #"{"image":"p.png","token":"t"}"#)
    }

    @Test func unknownResolvedIconKindDecodesToNil() throws {
        let text = ##"{"entries":{"appearance.tint":{"user":"#112233"}},"sharedAvailable":true,"resolvedIcon":{"glyph":"x"}}"##
        let settings = try decode(ProjectSettings.self, text)
        #expect(settings.resolvedIcon == nil)
        #expect(settings.sharedAvailable)
        #expect(settings[.tint].user == .string("#112233"))
        #expect(try decode(ProjectSettings.self, #"{"resolvedIcon":"junk"}"#).resolvedIcon == nil)
    }

    @Test func automaticIconIsNoLongerAKindButToleratedInContainers() throws {
        #expect(throws: DecodingError.self) { try decode(ProjectIcon.self, #"{"automatic":true}"#) }
        let entry = try decode(ProjectSettingEntry.self, #"{"user":{"automatic":true},"shared":{"symbol":"s"}}"#)
        #expect(entry.user == nil)
        #expect(entry.shared == .icon(.symbol("s")))
        let settings = try decode(ProjectSettings.self, #"{"entries":{"appearance.icon":{"user":{"automatic":true}}},"sharedAvailable":true}"#)
        #expect(settings[.icon].user == nil)
        #expect(settings.sharedAvailable)
        let user = try decode(ProjectUserSettings.self, #"{"icon":{"automatic":true},"iconAutomatic":true,"model":"m"}"#)
        #expect(user.icon == nil)
        #expect(user.model == "m")
        #expect(try json(ProjectUserSettings(model: "m")) == #"{"model":"m"}"#)
    }

    @Test func iconCandidateShapes() throws {
        let candidate = IconCandidate(path: "a/logo.png", kind: .file, token: "t1")
        #expect(try json(candidate) == #"{"kind":"file","path":"a/logo.png","token":"t1"}"#)
        #expect(try roundTrip(candidate) == candidate)
        for kind in [IconCandidateKind.xcodeAppIcon, .iconComposer, .android, .web, .file] {
            let item = IconCandidate(path: "p", kind: kind, token: "t")
            #expect(try roundTrip(item) == item)
        }
        #expect(try decode(IconCandidate.self, #"{"path":"p","kind":"hologram","token":"t"}"#).kind == .file)
        let params = ProjectIconCandidatesParams(projectID: Self.project)
        #expect(try roundTrip(params) == params)
        #expect(try json(params) == #"{"projectID":"h:p"}"#)
        let result = ProjectIconCandidates(candidates: [candidate])
        #expect(try roundTrip(result) == result)
        #expect(try json(ProjectIconCandidates(candidates: [])) == #"{"candidates":[]}"#)
        let request = Request.projectIconCandidates(params)
        #expect(request.method == "project.iconCandidates")
        let requestData = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: requestData) == .request(id: 1, request))
        let response = Response.projectIconCandidates(result)
        let responseData = try PercolatorJSON.encoder().encode(Envelope.response(id: 1, response))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: responseData) == .response(id: 1, response))
    }

    @Test func iconParamsPathsAreOptionalAndOldShapesDecode() throws {
        let image = try decode(ProjectIconImageParams.self, #"{"projectID":"h:p"}"#)
        #expect(image.path == nil)
        #expect(image.pixels == nil)
        let oldPath = try decode(ProjectIconImageParams.self, #"{"projectID":"h:p","path":"a/b.png"}"#)
        #expect(oldPath.pixels == nil)
        let sized = ProjectIconImageParams(projectID: Self.project, path: "a/b.png", pixels: 256)
        #expect(try roundTrip(sized) == sized)
        #expect(try json(sized) == #"{"path":"a/b.png","pixels":256,"projectID":"h:p"}"#)
        let withPath = ProjectIconImageParams(projectID: Self.project, path: "a/b.png")
        #expect(try roundTrip(withPath) == withPath)
        #expect(try json(withPath) == #"{"path":"a/b.png","projectID":"h:p"}"#)
        let old = try decode(ImportProjectIconParams.self, #"{"projectID":"h:p","data":"AQID","ext":"png"}"#)
        #expect(old.sourcePath == nil)
        #expect(old.data == Data([1, 2, 3]))
        let search = ImportProjectIconParams(projectID: Self.project, data: Data(), ext: "png", sourcePath: "a/b.png")
        #expect(try roundTrip(search) == search)
        #expect(try json(search) == #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a/b.png"}"#)
    }

    @Test func iconImageMessagesRoundTrip() throws {
        let image = ProjectIconImage(data: Data([1, 2, 3]), type: "png", token: "tok")
        #expect(try roundTrip(image) == image)
        let result = ImportProjectIconResult(path: ".percolator/icon.png")
        #expect(try roundTrip(result) == result)
        let params = ProjectIconImageParams(projectID: Self.project)
        #expect(try roundTrip(params) == params)
        let importParams = ImportProjectIconParams(projectID: Self.project, data: Data([9]), ext: "png")
        #expect(try roundTrip(importParams) == importParams)
        for request in [Request.projectIconImage(params), .projectImportIcon(importParams)] {
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        }
        #expect(Request.projectIconImage(params).method == "project.iconImage")
        #expect(Request.projectImportIcon(importParams).method == "project.importIcon")
        for response in [Response.projectIconImage(image), .projectIconImported(result)] {
            let data = try PercolatorJSON.encoder().encode(Envelope.response(id: 1, response))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .response(id: 1, response))
        }
    }

    @Test func valueShapes() throws {
        #expect(try json(ProjectSettingValue.string("opus")) == #""opus""#)
        #expect(try json(ProjectSettingValue.icon(.symbol("s"))) == #"{"symbol":"s"}"#)
        #expect(try decode(ProjectSettingValue.self, #""x""#).stringValue == "x")
        #expect(try decode(ProjectSettingValue.self, #"{"image":"x.png"}"#).iconValue == .image("x.png"))
        #expect(ProjectSettingValue.string("x").iconValue == nil)
        #expect(ProjectSettingValue.icon(.symbol("x")).stringValue == nil)
    }

    @Test func roundTrips() throws {
        let entry = ProjectSettingEntry(
            user: .string("u"), userApplied: false, shared: .icon(.image("i.png")), sharedApplied: false, inherited: .string("#B3122E"))
        #expect(try roundTrip(entry) == entry)
        #expect(try roundTrip(ProjectSettingEntry(user: .string("u"))).userApplied)
        let settings = ProjectSettings(
            entries: [.tint: entry, .effort: ProjectSettingEntry(shared: .string("high"))], sharedAvailable: true, localFileTracked: true)
        #expect(try roundTrip(settings) == settings)
        let user = ProjectUserSettings(tint: "#112233", icon: .symbol("s"), model: "m", effort: "low", permissionMode: "plan")
        #expect(try roundTrip(user) == user)
        let params = UpdateProjectSettingParams(projectID: Self.project, key: .icon, user: .set(.icon(.symbol("s"))), shared: .remove)
        #expect(try roundTrip(params) == params)
        for key in ProjectSettingKey.allCases { #expect(try roundTrip(key) == key) }
        let request = Request.projectUpdateSetting(params)
        #expect(request.method == "project.updateSetting")
        let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
    }

    @Test func entriesEncodeAsObjectKeyedByDottedKey() throws {
        let settings = ProjectSettings(entries: [.tint: ProjectSettingEntry(user: .string("#112233"))])
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any]
        let entries = object?["entries"] as? [String: Any]
        #expect(entries?.keys.sorted() == ["appearance.tint"])
        #expect((entries?["appearance.tint"] as? [String: Any])?["user"] as? String == "#112233")
    }

    @Test func unknownEntryKeyIsSkippedRestDecodes() throws {
        let text = ##"{"entries":{"appearance.tint":{"user":"#112233"},"future.thing":{"user":"x"}},"sharedAvailable":true,"localFileTracked":false}"##
        let settings = try decode(ProjectSettings.self, text)
        #expect(settings.entries.count == 1)
        #expect(settings[.tint].user == .string("#112233"))
        #expect(settings.sharedAvailable)
    }

    @Test func unknownEntryKeyWithIllShapedValueIsSkipped() throws {
        let text = ##"{"entries":{"appearance.tint":{"user":"#112233"},"future.thing":42,"other.thing":{"user":[1]}}}"##
        let settings = try decode(ProjectSettings.self, text)
        #expect(settings.entries.count == 1)
        #expect(settings[.tint].user == .string("#112233"))
    }

    @Test func knownEntryKeyWithIllShapedValueFails() {
        let text = ##"{"entries":{"appearance.tint":42}}"##
        #expect(throws: DecodingError.self) { try decode(ProjectSettings.self, text) }
    }

    @Test func unknownKeyFailsParamsDecoding() {
        let text = #"{"projectID":"h:p","key":"appearance.nope","user":{"remove":true}}"#
        #expect(throws: DecodingError.self) { try decode(UpdateProjectSettingParams.self, text) }
    }

    @Test func missingEntryReadsEmptyAndApplied() {
        let entry = ProjectSettings()[.model]
        #expect(entry.user == nil && entry.shared == nil && entry.inherited == nil)
        #expect(entry.sharedApplied)
        #expect(entry.effective == nil)
    }

    @Test func effectiveOrder() {
        var entry = ProjectSettingEntry(user: .string("u"), shared: .string("s"), inherited: .string("g"))
        #expect(entry.effective == .string("u"))
        entry.user = nil
        #expect(entry.effective == .string("s"))
        entry.sharedApplied = false
        #expect(entry.effective == .string("g"))
        entry.inherited = nil
        #expect(entry.effective == nil)
        // A user value the daemon stripped (gated, tracked local file, untrusted) yields to the applied shared one.
        entry = ProjectSettingEntry(user: .string("u"), userApplied: false, shared: .string("s"), inherited: .string("g"))
        #expect(entry.effective == .string("s"))
        entry.sharedApplied = false
        #expect(entry.effective == .string("g"))
    }

    @Test func entryWithoutUserAppliedDecodesAsApplied() throws {
        #expect(try decode(ProjectSettingEntry.self, #"{"user":"u"}"#).userApplied)
        #expect(try decode(ProjectSettingEntry.self, #"{"user":"u","userApplied":false}"#).userApplied == false)
    }

    @Test func entryWithoutSharedAppliedDecodesAsApplied() throws {
        #expect(try decode(ProjectSettingEntry.self, #"{"shared":"s"}"#).sharedApplied)
    }

    @Test func agentDefaultsSkipInheritedAndUntrustedShared() {
        let settings = ProjectSettings(entries: [
            .model: ProjectSettingEntry(shared: .string("sonnet"), inherited: .string("global")),
            .effort: ProjectSettingEntry(user: .string("low"), shared: .string("high")),
            .permissionMode: ProjectSettingEntry(shared: .string("plan"), sharedApplied: false),
            .tint: ProjectSettingEntry(inherited: .string("#B3122E")),
        ])
        #expect(settings.agentDefaults == AgentSettings(model: "sonnet", effort: "low", permissionMode: nil))
        let stripped = ProjectSettings(entries: [
            .permissionMode: ProjectSettingEntry(user: .string("bypassPermissions"), userApplied: false, shared: .string("plan")),
        ])
        #expect(stripped.agentDefaults == AgentSettings(permissionMode: "plan"))
        #expect(settings.effectiveTint == "#B3122E")
        #expect(ProjectSettings().effectiveTint == nil)
    }

    @Test func userSettingsSubscript() {
        var user = ProjectUserSettings()
        #expect(user.isEmpty)
        user[.tint] = .string("#112233")
        user[.icon] = .icon(.symbol("s"))
        user[.model] = .string("m")
        user[.effort] = .string("e")
        user[.permissionMode] = .string("p")
        user[.imageSize] = .string("small")
        #expect(user == ProjectUserSettings(tint: "#112233", icon: .symbol("s"), model: "m", effort: "e", permissionMode: "p", imageSize: "small"))
        for key in ProjectSettingKey.allCases where !key.isGitOnly { #expect(user[key] != nil) }
        user[.tint] = .icon(.symbol("x"))
        user[.icon] = .string("x")
        #expect(user.tint == "#112233" && user.icon == .symbol("s"))
        for key in ProjectSettingKey.allCases { user[key] = nil }
        #expect(user.isEmpty)
    }

    @Test func projectRoundTripsNewFieldsAndOldJSONDecodes() throws {
        let settings = ProjectSettings(entries: [.tint: ProjectSettingEntry(user: .string("#112233"))], sharedAvailable: true)
        let user = ProjectUserSettings(model: "m")
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true, settings: settings, userSettings: user)
        let decoded = try roundTrip(project)
        #expect(decoded.settings == settings)
        #expect(decoded.userSettings == user)
        let old = try decode(Project.self, #"{"id":"h:p","name":"p","path":"/p","isGitRepository":true}"#)
        #expect(old.settings == nil && old.userSettings == nil)
    }

    @Test func projectEncodeOmitsLegacyTintAndAgentDefaultsButOldJSONDecodes() throws {
        let project = Project(
            id: Self.project, name: "p", path: "/p", isGitRepository: true, tint: "#112233", agentDefaults: AgentSettings(model: "m"))
        let text = try json(project)
        #expect(!text.contains("tint") && !text.contains("agentDefaults"))
        let legacy = try decode(
            Project.self, ##"{"id":"h:p","name":"p","path":"/p","isGitRepository":true,"tint":"#112233","agentDefaults":{"model":"m"}}"##)
        #expect(legacy.tint == "#112233" && legacy.agentDefaults == AgentSettings(model: "m"))
    }

    @Test func unknownUserIconShapeDecodesToNilKeepingTheRest() throws {
        let settings = try decode(ProjectUserSettings.self, ##"{"tint":"#112233","icon":{"glyph":"x"},"model":"m"}"##)
        #expect(settings.icon == nil)
        #expect(settings.tint == "#112233")
        #expect(settings.model == "m")
        #expect(try decode(ProjectUserSettings.self, #"{"icon":"junk"}"#).isEmpty)
        let text = #"{"id":"h:p","name":"p","path":"/p","isGitRepository":false,"userSettings":{"icon":{"glyph":"x"},"model":"m"}}"#
        #expect(try decode(Project.self, text).userSettings?.model == "m")
    }
}
