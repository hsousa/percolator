import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/layout` (#1263): a session's daemon layout as a plain local client reads it, so a UI test checks
/// that an iOS-only change (the local split) left the Mac's layout as it was.
public struct FixtureLayoutRead: Codable, Equatable, Sendable {
    /// Host-qualified (`host:local`), as `FixtureInfo.sessions`.
    public var session: String

    public init(session: String) {
        self.session = session
    }

    /// Why it can't be read, nil when it can.
    var problem: String? {
        SessionID(string: session) == nil ? "session: a host-qualified id (host:local)" : nil
    }
}

extension FixtureDaemon {
    /// The session's layout in the daemon's snapshot now (its effective one: a session without a stored layout has the
    /// default).
    func layout(_ read: FixtureLayoutRead) async throws -> SessionLayout {
        guard let id = SessionID(string: read.session) else { throw FixtureError.unexpectedResponse("session \(read.session)") }
        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        await client.close()
        guard let session = welcome.snapshot.sessions.first(where: { $0.id == id }) else {
            throw FixtureError.unexpectedResponse("no session \(read.session)")
        }
        return session.effectiveLayout
    }
}
