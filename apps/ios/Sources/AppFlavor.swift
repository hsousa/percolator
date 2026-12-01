import Foundation
import PercolatorClient
import PercolatorProtocol

/// Which flavor this build is (`Config/Flavor.xcconfig` per configuration; the app and its extensions): Debug and Release are separate apps that never share state and
/// pair only with daemons of their own flavor (ADR 0002). Read from Info.plist keys the build settings fill in, so Swift
/// never names an App Group or keychain group.
struct AppFlavor: Equatable, Sendable {
    enum Build: String, Sendable {
        case debug = "Debug"
        case release = "Release"
    }

    /// An Info.plist key that is missing, empty or malformed (an unset or unexpanded build setting).
    struct Missing: Error, Equatable, CustomStringConvertible {
        var key: String
        var description: String { "Info.plist key \(key) is missing or malformed" }
    }

    var build: Build
    var appGroup: String
    /// Team-prefixed (`<team>.<app id>`).
    var keychainAccessGroup: String
    /// Invitation links (`percolator-dev` / `percolator`).
    var urlScheme: String
    /// The Mac app of the same flavor, the only one this app pairs with.
    var macAppName: String
    /// The push relay's https origin (`PERCOLATOR_PUSH_RELAY`, ADR 0033), canonical (`PushRelay.origin`).
    var pushRelay: String
    /// The APNs topic: this app's bundle id.
    var pushTopic: String

    init(
        build: Build, appGroup: String, keychainAccessGroup: String, urlScheme: String, macAppName: String,
        pushRelay: String = PushRelay.defaultOrigin, pushTopic: String
    ) {
        self.build = build
        self.appGroup = appGroup
        self.keychainAccessGroup = keychainAccessGroup
        self.urlScheme = urlScheme
        self.macAppName = macAppName
        self.pushRelay = pushRelay
        self.pushTopic = pushTopic
    }

    /// What this build registers at the relay as: Debug builds are signed for APNs' development environment
    /// (`aps-environment` in `Config/Debug.entitlements`), so they register with `sandbox: true`.
    var pushTarget: PushRelayRegistration.Target {
        PushRelayRegistration.Target(relay: pushRelay, topic: pushTopic, sandbox: build == .debug)
    }

    init(info: [String: Any]) throws {
        func value(_ key: String) throws -> String {
            guard let value = info[key] as? String, !value.isEmpty else { throw Missing(key: key) }
            return value
        }
        guard let build = Build(rawValue: try value("PercolatorBuild")) else { throw Missing(key: "PercolatorBuild") }
        let appGroup = try value("PercolatorAppGroup")
        let keychainAccessGroup = try value("PercolatorKeychainAccessGroup")
        // `$(AppIdentifierPrefix)` (team id + ".") left empty would make it the bare app id: a group nobody owns.
        guard keychainAccessGroup.split(separator: ".").first?.allSatisfy({ $0.isUppercase || $0.isNumber }) == true else {
            throw Missing(key: "PercolatorKeychainAccessGroup")
        }
        guard let pushRelay = PushRelay.origin(try value("PercolatorPushRelay")) else { throw Missing(key: "PercolatorPushRelay") }
        self.init(
            build: build, appGroup: appGroup, keychainAccessGroup: keychainAccessGroup, urlScheme: try value("PercolatorURLScheme"),
            macAppName: try value("PercolatorMacAppName"), pushRelay: pushRelay, pushTopic: try value("PercolatorPushTopic"))
    }

    static func current(bundle: Bundle = .main) throws -> AppFlavor {
        try AppFlavor(info: bundle.infoDictionary ?? [:])
    }
}
