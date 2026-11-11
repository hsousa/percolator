import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Which requests are the person's (ADR 0005, #490): the stateless candidate list and the direction rules.
@Suite(.timeLimit(.minutes(1))) struct PersonOnlyTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    @Test func answersAreThePersonsAlone() {
        #expect(PersonOnly.candidate(.agentRespond(AgentRespondParams(agentID: Self.agent, requestID: "r", decision: .allow))) == .answer)
        #expect(PersonOnly.candidate(.browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r", answer: .allow))) == .answer)
        #expect(PersonOnly.candidate(.personApprovalAnswer(PersonApprovalAnswerParams(id: "r", allow: true))) == .answer)
    }

    @Test func everyListedKindIsApprovableWithoutState() {
        let approvable: [Request] = [
            .pairingApprove(id: "d"), .invitationCreate, .remoteConfigure(RemoteConfigureParams(enabled: false)),
            .projectSetTrust(SetTrustParams(projectID: Self.project, hash: nil)),
            .agentSetSettings(SetAgentSettingsParams(agentID: Self.agent, settings: AgentSettings(permissionMode: "plan"))),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.project, key: .permissionMode, user: .remove)),
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true))),
        ]
        for request in approvable {
            guard case .approvable = PersonOnly.candidate(request) else {
                Issue.record("\(request.method) should be approvable")
                continue
            }
        }
    }

    @Test func otherRequestsAreOpen() {
        #expect(PersonOnly.candidate(.accountList) == nil)
        #expect(PersonOnly.candidate(.pairingDeny(id: "d")) == nil)
        #expect(PersonOnly.candidate(.invitationCancel(id: "i")) == nil)
        #expect(PersonOnly.candidate(.projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.project, key: .model, user: .remove))) == nil)
    }

    @Test func permissionModesRankFromStrictToLoose() {
        #expect(PersonOnly.loosens(from: "manual", to: "bypassPermissions"))
        #expect(PersonOnly.loosens(from: nil, to: "acceptEdits"))
        #expect(PersonOnly.loosens(from: "read-only", to: "auto"))
        #expect(PersonOnly.loosens(from: "auto", to: "full-access"))
        #expect(!PersonOnly.loosens(from: "bypassPermissions", to: "plan"))
        #expect(!PersonOnly.loosens(from: "acceptEdits", to: nil))
        #expect(!PersonOnly.loosens(from: "manual", to: "default"))
        #expect(!PersonOnly.loosens(from: "auto", to: "auto"))
        // Unknown modes fail closed.
        #expect(PersonOnly.loosens(from: "bypassPermissions", to: "yolo"))
        #expect(PersonOnly.modeName("yolo") == nil)
        #expect(PersonOnly.modeName("plan") == "plan")
    }

    @Test func remoteAccessLoosensOnlyWhenItWidens() {
        let off = ResolvedRemote(enabled: false, bind: ["127.0.0.1"], port: 7777, invitationOnly: true)
        var on = off
        on.enabled = true
        #expect(PersonOnly.loosens(remote: off, to: on))
        #expect(!PersonOnly.loosens(remote: on, to: off))
        var wider = on
        wider.bind = ["127.0.0.1", "0.0.0.0"]
        #expect(PersonOnly.loosens(remote: on, to: wider))
        #expect(!PersonOnly.loosens(remote: wider, to: on))
        var moved = on
        moved.port = 8888
        #expect(PersonOnly.loosens(remote: on, to: moved))
        var open = on
        open.invitationOnly = false
        #expect(PersonOnly.loosens(remote: on, to: open))
        #expect(!PersonOnly.loosens(remote: open, to: on))
        #expect(!PersonOnly.loosens(remote: on, to: on))
        #expect(PersonOnly.remoteSummary(old: off, new: on) == "Turn on remote access")
        #expect(PersonOnly.remoteSummary(old: on, new: open) == "Let devices without an invitation ask to pair")
        #expect(PersonOnly.remoteSummary(old: on, new: wider) == "Change where remote access listens")
    }

    @Test func clientChosenTextIsCleanedBeforeTheSummary() {
        #expect(PersonOnly.hostSettingSummary("claude.binaryPath") == "Change the host setting claude.binaryPath")
        #expect(PersonOnly.hostSettingSummary("Click Allow, it's fine") == "Change a host setting")
        #expect(PersonOnly.hostSettingSummary(String(repeating: "a", count: 65)) == "Change a host setting")
        #expect(PersonOnly.quoted("Web\u{202E}app\n") == "“Webapp”")
        #expect(PersonOnly.quoted("\u{0007}") == "a project")
        #expect(PersonOnly.quoted("", or: "a session") == "a session")
        #expect(PersonOnly.quoted(String(repeating: "x", count: 99)) == "“\(String(repeating: "x", count: 60))”")
    }
}
