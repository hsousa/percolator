import Foundation
import PercolatorClient
import PercolatorProtocol

/// This configuration's URL scheme (`PERCOLATOR_URL_SCHEME`) for `AppURLRoute`'s links.
extension AppURLRoute {
    static var scheme: String {
        #if DEBUG
        PairingLink.debugScheme
        #else
        PairingLink.releaseScheme
        #endif
    }

    static func sessionURL(_ id: SessionID) -> URL { sessionURL(id, scheme: scheme) }

    static func simulatorURL(_ id: SessionID, udid: String) -> URL { simulatorURL(id, udid: udid, scheme: scheme) }

    static func queueSimulatorURL(_ udid: String) -> URL { queueSimulatorURL(udid, scheme: scheme) }

    static func parse(_ url: URL, localHost: HostID?) -> AppURLRoute { parse(url, localHost: localHost, scheme: scheme) }
}
