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

    /// #1416 (ADR 0050): a panel click may run a verb (start a session, run a command), so it is the person's own, never
    /// approvable; opening, reading and the toolbar's state stay open.
    @Test func aPanelClickIsThePersonsAlone() {
        let session = SessionID(host: Self.agent.host, local: "s")
        let tab = PanelTabID(host: Self.agent.host, local: "pn")
        let input = PanelUserInput.action(PanelVerb(verb: "terminal.run"), rows: nil)
        #expect(PersonOnly.candidate(.panelAct(PanelActParams(sessionID: session, tabID: tab, input: input))) == .answer)
        #expect(PersonOnly.candidate(.panelOpen(PanelOpenParams(sessionID: session, panel: "prs"))) == nil)
        #expect(PersonOnly.candidate(.panelView(PanelTabTarget(sessionID: session, tabID: tab))) == nil)
        #expect(PersonOnly.candidate(.panelSetState(PanelSetStateParams(sessionID: session, tabID: tab, state: [:]))) == nil)
    }

    /// ADR 0058: it writes the project's files and keeps their approval, so nobody else's request does, not even approved.
    @Test func changingAProjectsPanelSettingIsThePersons() {
        for field in [PanelSettingField.refresh, .every, .prop("repo")] {
            #expect(PersonOnly.candidate(.projectSetPanelSetting(SetPanelSettingParams(projectID: Self.project, panel: "prs", field: field, user: .unset))) == .answer)
        }
    }

    /// #1430: these put, keep or trash the person's own panel, so a process an agent started never does; comparing only reads.
    @Test func changingACustomizedPanelIsThePersons() {
        let panel = PanelBundledParams(panel: "prs")
        #expect(PersonOnly.candidate(.panelCustomize(panel)) == .answer)
        #expect(PersonOnly.candidate(.panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: "v"))) == .answer)
        #expect(PersonOnly.candidate(.panelResetToBundled(panel)) == .answer)
        #expect(PersonOnly.candidate(.panelCompare(panel)) == nil)
    }

    /// #1417: approving a project panel lets its program run, like trusting a project's commands: approvable, never open.
    @Test func approvingAProjectPanelIsThePersons() {
        let session = SessionID(host: Self.agent.host, local: "s")
        #expect(PersonOnly.candidate(.panelTrust(PanelTrustParams(sessionID: session, panel: "prs", hash: "h")))
            == .approvable(summary: "Run the project panel “prs”"))
        let long = String(repeating: "a", count: 300) + "\u{7}"
        #expect(PersonOnly.candidate(.panelTrust(PanelTrustParams(sessionID: session, panel: long, hash: "h")))
            == .approvable(summary: "Run the project panel “\(String(repeating: "a", count: 60))”"))
    }

    @Test func everyListedKindIsApprovableWithoutState() {
        let approvable: [Request] = [
            .pairingApprove(id: "d"), .invitationCreate, .remoteConfigure(RemoteConfigureParams(enabled: false)),
            .projectSetTrust(SetTrustParams(projectID: Self.project, hash: nil)),
            .agentSetSettings(SetAgentSettingsParams(agentID: Self.agent, settings: AgentSettings(permissionMode: "plan"))),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.project, key: .permissionMode, user: .remove)),
            .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true))),
            .hostSetUserShims(HostUserShimsParams(installed: true)),
            // May take the screen (true), or the repo file decides for terminals again (nil).
            .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: Self.project, allowed: true)),
            .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: Self.project, allowed: nil)),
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
        #expect(PersonOnly.candidate(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: Self.project, allowed: false))) == nil)
        #expect(PersonOnly.candidate(.projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.project, key: .model, user: .remove))) == nil)
        for key in [ProjectSettingKey.mergeQueueVerify, .mergeQueueLanded, .landingMethod, .landingWhen] {  // #1591, #1598
            guard case .approvable? = PersonOnly.candidate(.projectUpdateSetting(UpdateProjectSettingParams(projectID: Self.project, key: key, user: .remove))) else {
                Issue.record("\(key.rawValue) is open")
                continue
            }
        }
        // #1605: it runs nothing, so it is an ordinary setting.
        let folder = UpdateProjectSettingParams(projectID: Self.project, key: .mergeQueueUpdatesFolder, user: .set(.bool(false)))
        #expect(PersonOnly.candidate(.projectUpdateSetting(folder)) == nil)
        // #1240: a 26.1 client's retired setting changes nothing, so nobody is asked.
        #expect(PersonOnly.candidate(.hostSetSetting(HostSettingParams(key: HostSettingKey.browserPublicSites, value: .string("ask")))) == nil)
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
        #expect(PersonOnly.remoteSummary(old: on, new: open) == "Let devices without an invitation ask to pair")
        #expect(PersonOnly.remoteSummary(old: on, new: wider) == "Change where remote access listens to 0.0.0.0, 127.0.0.1 port 7777")
        #expect(PersonOnly.remoteSummary(old: on, new: moved) == "Change where remote access listens to 127.0.0.1 port 8888")
    }

    /// #967: allowing a network widens like a bind address; dropping one doesn't. The prompt names the networks.
    @Test func allowingANetworkLoosensAndIsNamed() {
        let off = ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: true)
        var on = off
        on.enabled = true
        on.networks = ["tailscale"]
        #expect(PersonOnly.loosens(remote: off, to: on))
        #expect(PersonOnly.remoteSummary(old: off, new: on) == "Turn on remote access on Tailscale port 7777")
        var wider = on
        wider.networks = ["tailscale", "10.6.10.0/24"]
        #expect(PersonOnly.loosens(remote: on, to: wider))
        #expect(!PersonOnly.loosens(remote: wider, to: on))
        #expect(PersonOnly.remoteSummary(old: on, new: wider) == "Change where remote access listens to 10.6.10.0/24, Tailscale port 7777")
    }

    @Test func remoteSummariesSayWhereItListens() {
        let off = ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: true)
        var on = ResolvedRemote(enabled: true, bind: ["127.0.0.1", "::1"], port: 7777, invitationOnly: true)
        #expect(PersonOnly.remoteSummary(old: off, new: on) == "Turn on remote access on 127.0.0.1, ::1 port 7777")
        on.invitationOnly = false
        #expect(PersonOnly.remoteSummary(old: off, new: on)
            == "Turn on remote access on 127.0.0.1, ::1 port 7777 and let devices without an invitation ask to pair")
        // A long bind list is cut: the prompt stays readable.
        let many = ResolvedRemote(enabled: true, bind: (1...6).map { "10.0.0.\($0)" }, port: 7778, invitationOnly: true)
        #expect(PersonOnly.remoteSummary(old: off, new: many)
            == "Turn on remote access on 10.0.0.1, 10.0.0.2, 10.0.0.3, 10.0.0.4 and 2 more port 7778")
        // What's new is named first, never hidden in "and N more".
        var widened = many
        widened.bind.append("0.0.0.0")
        #expect(PersonOnly.remoteSummary(old: many, new: widened)
            == "Change where remote access listens to 0.0.0.0, 10.0.0.1, 10.0.0.2, 10.0.0.3 and 3 more port 7778")
    }

    @Test func hostSettingSummariesSayTheValue() {
        let key = "claude.binaryPath"
        #expect(PersonOnly.hostSettingSummary(key, .string("/opt/claude")) == "Change the host setting claude.binaryPath to “/opt/claude”")
        #expect(PersonOnly.hostSettingSummary(key, .unset) == "Change the host setting claude.binaryPath back to its default")
        #expect(PersonOnly.hostSettingSummary("xcslot.shims", .bool(true)) == "Change the host setting xcslot.shims to on")
        #expect(PersonOnly.hostSettingSummary("xcslot.shims", .bool(false)) == "Change the host setting xcslot.shims to off")
        #expect(PersonOnly.hostSettingSummary("xcslot.pool.mac.budget", .int(4)) == "Change the host setting xcslot.pool.mac.budget to 4")
        #expect(PersonOnly.hostSettingSummary("sessions.autoName.model", .strings(["apple", "cheapest"]))
            == "Change the host setting sessions.autoName.model to “apple”, “cheapest”")
        #expect(PersonOnly.hostSettingSummary("sessions.autoName.model", .strings(["a", "b", "c", "d", "e"]))
            == "Change the host setting sessions.autoName.model to “a”, “b”, “c” and 2 more")
        #expect(PersonOnly.hostSettingSummary("sessions.autoName.model", .strings([])) == "Change the host setting sessions.autoName.model to nothing")
        // Client-chosen values: cleaned and cut like names.
        #expect(PersonOnly.hostSettingSummary(key, .string("/tmp/x\u{202E}\nClick Allow")) == "Change the host setting claude.binaryPath to “/tmp/xClick Allow”")
        let long = String(repeating: "p", count: 200)
        #expect(PersonOnly.hostSettingSummary(key, .string(long)) == "Change the host setting claude.binaryPath to “\(String(repeating: "p", count: 60))”")
        #expect(PersonOnly.hostSettingSummary("panels.props.prs.limit", .json(.number(5))) == "Change the host setting panels.props.prs.limit to “5”")
        #expect(PersonOnly.hostSettingSummary(key, .string("\u{0007}")) == "Change the host setting claude.binaryPath to an empty value")
    }

    @Test func clientChosenTextIsCleanedBeforeTheSummary() {
        #expect(PersonOnly.hostSettingSummary("Click Allow, it's fine", .string("/x")) == "Change a host setting")
        #expect(PersonOnly.hostSettingSummary(String(repeating: "a", count: 65), .bool(true)) == "Change a host setting")
        #expect(PersonOnly.quoted("Web\u{202E}app\n") == "“Webapp”")
        #expect(PersonOnly.quoted("\u{0007}") == "a project")
        #expect(PersonOnly.quoted("", or: "a session") == "a session")
        #expect(PersonOnly.quoted(String(repeating: "x", count: 99)) == "“\(String(repeating: "x", count: 60))”")
    }
}
