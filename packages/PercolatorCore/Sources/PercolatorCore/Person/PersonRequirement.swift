import Foundation
import LightweightCodeRequirements
import Security

/// Who may take a person ticket from the rendezvous (ADR 0005): the app or its menu bar helper, checked by the kernel's
/// view of the sending process (XPC audit token, captured at send time; never `LOCAL_PEERTOKEN`). Built once at launch.
struct PersonRequirement: Equatable, Sendable {
    enum Identity: Equatable, Sendable {
        /// A team-signed build: a certificate-chained signature (development, Developer ID or App Store) with the daemon's
        /// own team and one of `signingIdentifiers`; `hardenedRuntime` when the daemon itself runs hardened (Release):
        /// the peer must then be hardened and state `get-task-allow` = false. Hardened, not the daemon's own
        /// `get-task-allow`, is the signal: `embed-daemon.sh` never gives the daemon one, Debug included.
        case team(id: String, signingIdentifiers: [String], hardenedRuntime: Bool)
        /// An ad hoc build: exactly these executables, by code directory hash, pinned at launch. Weaker: anyone who can
        /// replace the bundle's executable before the daemon starts gets pinned instead.
        case cdhashes([Data])
    }

    let identity: Identity

    static let getTaskAllow = "com.apple.security.get-task-allow"

    /// The daemon's own signature: what decides between `.team` and `.cdhashes`.
    struct OwnSignature: Equatable, Sendable {
        var teamID: String?
        var hardenedRuntime: Bool
    }

    enum ResolveError: Error, Equatable, CustomStringConvertible {
        case noBundles
        case missingBundleIdentifier(URL)
        case unsigned(URL)

        var description: String {
            switch self {
            case .noBundles: "the app bundle is unknown"
            case .missingBundleIdentifier(let url): "no bundle identifier in \(url.path)"
            case .unsigned(let url): "can't read the code signature of \(url.path)"
            }
        }
    }

    /// The bundles that count as the person: the app holding the daemon (`<App>.app/Contents/Helpers/percolatord`) and
    /// the menu bar helper (`<Menu>.app/Contents/MacOS/<Menu>`, from `--menu-bar`).
    static func personBundles(daemonDirectory: URL?, menuBarExecutable: URL?) -> [URL] {
        let app = daemonDirectory.map { $0.deletingLastPathComponent().deletingLastPathComponent() }
        let menu = menuBarExecutable.map { $0.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
        return [app, menu].compactMap { $0?.standardizedFileURL }
    }

    /// `bundles`: the app and its menu bar helper. `cdhash` reads a bundle's executable's code directory hash (a seam).
    static func resolve(
        bundles: [URL], own: OwnSignature, cdhash: (URL) throws -> Data = PersonRequirement.cdhash(ofBundle:)
    ) throws -> PersonRequirement {
        guard !bundles.isEmpty else { throw ResolveError.noBundles }
        if let team = own.teamID {
            let identifiers = try bundles.map { bundle in
                guard let id = Bundle(url: bundle)?.bundleIdentifier else { throw ResolveError.missingBundleIdentifier(bundle) }
                return id
            }
            return PersonRequirement(identity: .team(id: team, signingIdentifiers: identifiers, hardenedRuntime: own.hardenedRuntime))
        }
        return PersonRequirement(identity: .cdhashes(try bundles.map(cdhash)))
    }

    /// The process requirement the XPC listener enforces on every peer.
    func codeRequirement() throws -> ProcessCodeRequirement {
        switch identity {
        case let .team(team, identifiers, hardened):
            try ProcessCodeRequirement.allOf {
                ValidationCategory.in(.development, .developerID, .appStore)
                TeamIdentifier(team)
                SigningIdentifier.in(identifiers)
                if hardened {
                    ProcessCodeSigningFlags.isSuperset(of: [.isHardenedRuntimeEnforced])
                    // #542: no debuggable (development-signed) peer. LWCR can't match an absent key, so Release peers
                    // state it (`apps/mac/Release.entitlements`; release.sh checks the export kept it).
                    EntitlementsQuery.key(Self.getTaskAllow).match(false)
                }
            }
        case .cdhashes(let hashes):
            try ProcessCodeRequirement.allOf {
                CodeDirectoryHash.in(hashes)
            }
        }
    }

    /// The running daemon's team and hardened runtime flag. No team (ad hoc or linker signed) reads as nil.
    static func ownSignature() throws -> OwnSignature {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { throw ResolveError.unsigned(URL(fileURLWithPath: CommandLine.arguments[0])) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            throw ResolveError.unsigned(URL(fileURLWithPath: CommandLine.arguments[0]))
        }
        let info = try signingInformation(staticCode, url: URL(fileURLWithPath: CommandLine.arguments[0]))
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        return OwnSignature(
            teamID: info[kSecCodeInfoTeamIdentifier as String] as? String,
            hardenedRuntime: flags & SecCodeSignatureFlags.runtime.rawValue != 0
        )
    }

    /// The code directory hash of a bundle's main executable (or of a bare executable).
    static func cdhash(ofBundle url: URL) throws -> Data {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else { throw ResolveError.unsigned(url) }
        guard let hash = try signingInformation(staticCode, url: url)[kSecCodeInfoUnique as String] as? Data else { throw ResolveError.unsigned(url) }
        return hash
    }

    private static func signingInformation(_ code: SecStaticCode, url: URL) throws -> [String: Any] {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { throw ResolveError.unsigned(url) }
        return info
    }
}
