import Foundation
import Testing
import UserNotifications
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

/// A pushed notification (#1129) takes the connected notifications' paths: a tap opens the session on the phone's
/// host, Allow / Deny answer the approval (#438 shares the categories).
@Suite(.timeLimit(.minutes(1))) struct PushNoticeRoutingTests {
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s1")
    static let agent = AgentID(host: HostID(rawValue: "mac"), local: "a1")

    static func notice(approval: HostNotificationApproval? = nil, agent: AgentID? = nil) -> PushNotice {
        PushNotice(host: "h-a", alert: PushAlert(
            hostID: "mac", hostName: "Studio", sessionID: session, agentID: agent, notificationID: "n1", kind: .waiting, title: "t", body: "b",
            approval: approval, needsYouCount: 1, sentAt: Date(timeIntervalSince1970: 0)))
    }

    @Test func aTapOpensTheSessionOnThePhonesHost() {
        let click = NotificationClick(userInfo: Self.notice().userInfo)
        #expect(click == .session(HostSession(host: .remote("h-a"), session: Self.session)))
    }

    /// #1454: the agent the push is about; an approval's own wins.
    @Test func aTapOpensTheAgentsTabWhenThePushNamesOne() {
        let target = HostSession(host: .remote("h-a"), session: Self.session)
        #expect(NotificationClick(userInfo: Self.notice(agent: Self.agent).userInfo) == .session(target, agent: Self.agent))
        let approval = HostNotificationApproval(agent: Self.agent, request: "r1")
        #expect(NotificationClick(userInfo: Self.notice(approval: approval).userInfo) == .session(target, agent: Self.agent))
    }

    @Test func approvalActionsAnswerTheRequest() {
        let userInfo = Self.notice(approval: HostNotificationApproval(agent: Self.agent, request: "r1")).userInfo
        let action = NotificationAction(userInfo: userInfo, actionIdentifier: NotificationAction.allowIdentifier)
        #expect(action == .respond(host: .remote("h-a"), session: Self.session, agent: Self.agent, request: "r1", allow: true))
    }

    @Test func theKeysAndCategoriesAreTheConnectedOnes() {
        #expect(PushNotice.hostKey == NotificationClick.hostKey)
        #expect(PushNotice.sessionKey == NotificationClick.sessionKey)
        #expect(PushNotice.agentKey == NotificationAction.agentKey)
        #expect(PushNotice.requestKey == NotificationAction.requestKey)
        #expect(PushNotice.approvalCategory == NotificationAction.approvalCategory)
    }
}
