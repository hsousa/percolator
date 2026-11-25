import Foundation
import SystemConfiguration

/// The stable names a route can use besides this Mac's addresses (#968): `<LocalHostName>.local` (Bonjour) and the
/// Tailscale MagicDNS name. nil = none.
struct RouteNames: Sendable, Equatable {
    var local: String?
    var tailscale: String?

    init(local: String? = nil, tailscale: String? = nil) {
        self.local = local
        self.tailscale = tailscale
    }
}

/// Reads `RouteNames` from the system: the local host name from System Configuration, the MagicDNS name from the
/// Tailscale CLI's `status --json` (`Self.DNSName`). No CLI, a stopped Tailscale or anything unparseable = no name.
enum RouteNameReader {
    /// Where the Tailscale CLI lives, first present wins: the Mac app's own binary (App Store and standalone), then
    /// Homebrew and the open-source install.
    static let tailscaleCLIs = [
        URL(filePath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale"),
        URL(filePath: "/opt/homebrew/bin/tailscale"),
        URL(filePath: "/usr/local/bin/tailscale"),
    ]
    static let timeout: Duration = .seconds(5)

    static func read(runner: any CommandRunning = ProcessRunner(), clis: [URL] = tailscaleCLIs) async -> RouteNames {
        let local = localName(SCDynamicStoreCopyLocalHostName(nil) as String?)
        return RouteNames(local: local, tailscale: await tailscaleName(runner: runner, clis: clis))
    }

    /// `<raw>.local`, or nil unless `raw` is one DNS label.
    static func localName(_ raw: String?) -> String? {
        guard let raw, isLabel(Substring(raw)) else { return nil }
        return raw + ".local"
    }

    static func tailscaleName(runner: any CommandRunning, clis: [URL]) async -> String? {
        guard let cli = clis.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
        guard let result = try? await runner.run(
            cli, arguments: ["status", "--json"], currentDirectory: nil, environment: nil, timeout: timeout
        ), result.status == 0 else { return nil }
        return tailscaleName(statusJSON: Data(result.stdout.utf8))
    }

    /// `Self.DNSName` without its trailing dot, when it is a hostname.
    static func tailscaleName(statusJSON: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: statusJSON) as? [String: Any],
              let own = object["Self"] as? [String: Any], let dnsName = own["DNSName"] as? String else { return nil }
        let name = dnsName.hasSuffix(".") ? String(dnsName.dropLast()) : dnsName
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 253, !labels.isEmpty, labels.allSatisfy(isLabel) else { return nil }
        return name
    }

    /// 1-63 ASCII letters, digits and inner hyphens.
    private static func isLabel(_ label: Substring) -> Bool {
        guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-" else { return false }
        return label.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
        }
    }
}
