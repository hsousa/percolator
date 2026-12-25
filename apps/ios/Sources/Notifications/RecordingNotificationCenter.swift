#if DEBUG
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// `-UITesting`'s notification centre (#438): keeps what the app posted and removed, as the system's delivered list
/// would, so a UI test reads it and answers it through `DebugNotificationList` (no Springboard, no permission prompt).
final class RecordingNotificationCenter: NotificationPosting, @unchecked Sendable {
    @MainActor let list: RecordedNotifications

    @MainActor init() {
        list = RecordedNotifications()
    }

    func post(_ content: NotificationContent) async {
        let entry = RecordedNotifications.Entry(
            identifier: content.identifier, text: "\(content.title) · \(content.body)", category: content.categoryIdentifier,
            userInfo: content.userInfo)
        let stale = content.staleIdentifiers
        await MainActor.run { list.post(entry, replacing: stale) }
    }

    func removeDelivered(host: HostRef, session: SessionID, agent: AgentID?) async {
        let ids = NotificationContent.readIdentifiers(host: host, session: session, agent: agent)
        await MainActor.run { list.remove { ids.contains($0) } }
    }

    func removeDelivered(identifiers: [String]) {
        Task { @MainActor in list.remove { identifiers.contains($0) } }
    }

    func removeAllDelivered(host: HostRef, session: SessionID) async {
        await MainActor.run { list.remove { NotificationContent.isIdentifier($0, of: session, on: host) } }
    }

    func removeAllDelivered(host: HostRef) async {
        await MainActor.run { list.remove { NotificationContent.isIdentifier($0, of: host) } }
    }

    func postPairing(_ content: PairingNotificationContent) async {}
    func removePairing(id: String) async {}

    func postPersonApproval(_ content: PersonApprovalNotificationContent) async {
        let entry = RecordedNotifications.Entry(
            identifier: content.identifier, text: "\(content.title) · \(content.body)", category: content.categoryIdentifier,
            userInfo: content.userInfo)
        await MainActor.run { list.post(entry, replacing: []) }
    }

    func delivered() async -> [DeliveredNotification] {
        await MainActor.run { list.entries.map { DeliveredNotification(identifier: $0.identifier, userInfo: $0.userInfo, date: $0.date) } }
    }
}

@MainActor @Observable
final class RecordedNotifications {
    struct Entry: Identifiable {
        let identifier: String
        let text: String
        let category: String?
        let userInfo: [String: String]
        var date = Date.now
        var id: String { identifier }
    }

    private(set) var entries: [Entry] = []

    func post(_ entry: Entry, replacing stale: [String]) {
        entries.removeAll { $0.identifier == entry.identifier || stale.contains($0.identifier) }
        entries.append(entry)
    }

    func remove(where matches: (String) -> Bool) {
        entries.removeAll { matches($0.identifier) }
    }
}

/// Under `-UITesting`: the recorded notifications, newest last, each with its category's actions. Ids
/// `debug.notification` (label = title · body) and `debug.notification.<action id>`; a reply sends `replyText`.
struct DebugNotificationList: View {
    static let replyText = "From the UI test"
    let list: RecordedNotifications
    let respond: @MainActor (NotificationAction) async -> Void

    var body: some View {
        if !list.entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(list.entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.text)
                            .font(.footnote)
                            .accessibilityIdentifier("debug.notification")
                        HStack {
                            // A tap on the notification itself.
                            Button("open") {
                                guard let response = NotificationAction(
                                    userInfo: entry.userInfo, actionIdentifier: UNNotificationDefaultActionIdentifier) else { return }
                                Task { await respond(response) }
                            }
                            .font(.caption)
                            .accessibilityIdentifier("debug.notification.open")
                            ForEach(Self.actions(entry.category), id: \.self) { action in
                                Button(action) {
                                    let text = action == NotificationAction.replyIdentifier ? Self.replyText : nil
                                    guard let response = NotificationAction(userInfo: entry.userInfo, actionIdentifier: action, text: text) else { return }
                                    Task { await respond(response) }
                                }
                                .font(.caption)
                                .accessibilityIdentifier("debug.notification.\(action)")
                            }
                        }
                    }
                }
            }
            .padding(8)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 12)
        }
    }

    /// The category's action ids, as `NotificationCategories` registers them.
    static func actions(_ category: String?) -> [String] {
        NotificationCategories.all.first { $0.identifier == category }?.actions.map(\.identifier) ?? []
    }
}
#endif
