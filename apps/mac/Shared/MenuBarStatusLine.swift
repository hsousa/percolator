import Foundation
import PercolatorClient
import PercolatorProtocol

/// The status line at the top of the menu bar popover (#210), derived purely from the store's connection, the
/// handshake's version and the mismatch the store holds, so every state is unit-tested without a view.
enum MenuBarStatusLine: Equatable, Sendable {
    case connected(version: String, protocolVersion: Int)
    case reconnecting
    case mismatch(version: String?, protocolVersion: Int?, text: String)

    @MainActor static func make(
        connection: DaemonStore.Connection,
        welcome: (version: String, protocolVersion: Int)?,
        mismatch: MismatchInfo?,
        mismatchText: String?
    ) -> MenuBarStatusLine {
        switch connection {
        case .connected:
            guard let welcome else { return .reconnecting }
            return .connected(version: bare(welcome.version), protocolVersion: welcome.protocolVersion)
        case .versionMismatch:
            let details = mismatch?.details
            return .mismatch(
                version: details.map { bare($0.daemonVersion) },
                protocolVersion: details?.protocolVersion,
                text: mismatchText ?? MenuBarHelperModel.mismatchText(for: mismatch))
        case .connecting, .reconnecting, .blocked, .stopped:
            return .reconnecting
        }
    }

    /// The words of the status line.
    var text: String {
        switch self {
        case .connected(let version, let protocolVersion): Self.daemon(version, protocolVersion)
        case .reconnecting: String(localized: "Reconnecting…")
        case .mismatch(let version?, let protocolVersion?, _): Self.daemon(version, protocolVersion)
        case .mismatch: String(localized: "Version mismatch")
        }
    }

    /// A second line under the status: the mismatch text.
    var note: String? {
        if case .mismatch(_, _, let text) = self { text } else { nil }
    }

    private static func daemon(_ version: String, _ protocolVersion: Int) -> String {
        String(localized: "Daemon v\(version) · protocol \(protocolVersion)")
    }

    private static func bare(_ version: String) -> String {
        version.hasPrefix("v") ? String(version.dropFirst()) : version
    }
}
