import Foundation
import PercolatorProtocol

/// How a request that only the person may make is gated (ADR 0005, #490). Nil from a classifier = open: today's authority.
public enum PersonOnly: Hashable, Sendable {
    /// An answer (`agent.respond`, `browserSites.answer`, `person.approval.answer`): the person's alone, never approvable.
    case answer
    /// A loosening change; a client that isn't the person may ask the person (`person.approval`). `summary` is
    /// daemon-worded, shown in the prompt.
    case approvable(summary: String)

    /// The fail-closed reading without state: every kind on the ADR's list counts as loosening, in either direction.
    /// `RequestHandling`'s default; `RequestHandler` narrows it to the loosening direction from current state.
    public static func candidate(_ request: Request) -> PersonOnly? {
        switch request {
        case .agentRespond, .browserSitesAnswer, .personApprovalAnswer: .answer
        case .pairingApprove: .approvable(summary: "Pair a new device with this Mac")
        case .invitationCreate: .approvable(summary: "Create an invitation to pair a device")
        case .remoteConfigure: .approvable(summary: "Change remote access")
        case .projectSetTrust: .approvable(summary: "Trust a project's committed commands")
        case .agentSetSettings: .approvable(summary: "Change an agent's permission mode")
        case .projectUpdateSetting(let params) where params.key == .permissionMode:
            .approvable(summary: "Change a project's default permission mode")
        case .hostSetSetting(let params): .approvable(summary: hostSettingSummary(params.key))
        default: nil
        }
    }

    /// Strictness of a permission mode, both providers' (lower = asks more). Nil (nothing set anywhere) = the provider's
    /// default, which asks. Unknown modes rank loosest: fails closed.
    static func rank(_ mode: String?) -> Int {
        switch mode {
        case "plan", "dontAsk", "read-only": 0
        case nil, "manual", "default": 1
        case "acceptEdits": 2
        case "auto": 3
        case "bypassPermissions", "full-access": 4
        default: 5
        }
    }

    static func loosens(from old: String?, to new: String?) -> Bool {
        rank(new) > rank(old)
    }

    /// Turning remote access on, any bind address not bound before, another port, or `invitationOnly` off. A narrower bind
    /// list, turning it off or `invitationOnly` on stay open.
    static func loosens(remote old: ResolvedRemote, to new: ResolvedRemote) -> Bool {
        (new.enabled && !old.enabled) || !Set(new.bind).isSubset(of: Set(old.bind)) || new.port != old.port
            || (old.invitationOnly && !new.invitationOnly)
    }

    static func remoteSummary(old: ResolvedRemote, new: ResolvedRemote) -> String {
        if new.enabled && !old.enabled { return "Turn on remote access" }
        if old.invitationOnly && !new.invitationOnly { return "Let devices without an invitation ask to pair" }
        return "Change where remote access listens"
    }

    /// The key only when it reads like one: a client picks it, the prompt must not show its prose.
    static func hostSettingSummary(_ key: String) -> String {
        let plain = !key.isEmpty && key.utf8.count <= 64
            && key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || ".-_".unicodeScalars.contains($0) }
        return plain ? "Change the host setting \(key)" : "Change a host setting"
    }

    /// A name a client chose (project, session), cleaned and cut, in quotes.
    static func quoted(_ name: String, or fallback: String = "a project") -> String {
        let cleaned = DeviceName.cleaned(name)
        return cleaned.isEmpty ? fallback : "“\(String(cleaned.prefix(60)))”"
    }

    /// A permission mode as the prompt names it: only known modes, else nothing.
    static func modeName(_ mode: String?) -> String? {
        guard let mode, rank(mode) < 5 else { return nil }
        return mode
    }
}
