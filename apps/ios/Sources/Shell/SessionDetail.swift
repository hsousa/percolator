import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The selected session's detail: a stand-in naming it until the session workspace (#435). Showing it clears the
/// session's unread mark while the app is in front (`SessionsListRules.marksSeen`).
struct SessionDetail: View {
    let session: Session
    let host: HostConnection

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let project = host.store.projects.first { $0.id == session.projectID }?.name
        ContentUnavailableView {
            Label(session.name, systemImage: "rectangle.split.2x1")
        } description: {
            Text([project, host.name].compactMap(\.self).joined(separator: " · "))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session.detail")
        .navigationTitle(session.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: SeenKey(id: session.id, unread: session.unread, active: scenePhase == .active)) {
            guard SessionsListRules.marksSeen(session, isActive: scenePhase == .active) else { return }
            _ = try? await host.store.markSeen(session.id)
        }
    }

    private struct SeenKey: Equatable {
        let id: SessionID
        let unread: Bool
        let active: Bool
    }
}
