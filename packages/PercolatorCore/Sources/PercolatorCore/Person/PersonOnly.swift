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
        case .agentRespond, .browserSitesAnswer, .personApprovalAnswer, .sessionPlanAnswer, .sessionAnswerProjectRequest, .sessionRevokePlan, .projectSetPlanApproval,
             .sessionDetach, .heldMessageAnswer: .answer
        // #1416 (ADR 0050): a panel click may run a verb; only the person's own click does.
        case .panelAct: .answer
        // ADR 0058: it writes the project's files and keeps their approval, so an agent's values are never approved this way.
        case .projectSetPanelSetting: .answer
        // #1430: they put, keep or trash the person's own panel. `panel.compare` only reads.
        case .panelCustomize, .panelKeepCustomized, .panelResetToBundled: .answer
        // ADR 0061 (#1591): what may be pushed, and archiving unasked. Removing and pausing only hold back.
        case .mergeQueueAnswerConsent, .mergeQueueForgetConsent, .mergeQueueResume, .mergeQueueSetArchiveWhenLanded: .answer
        // ADR 0063 (#1605): it changes files in the project folder, maybe while something works there.
        case .mergeQueueUpdateFolder: .answer
        // Its commands decide what is checked before a push and run after one.
        case .projectUpdateSetting(let params) where params.key.isMergeQueueCommand:
            .approvable(summary: "Change a project's merge queue commands")
        // How work reaches the remote, and whether anybody is asked first (ADR 0065).
        case .projectUpdateSetting(let params) where params.key.isLandingChoice:
            .approvable(summary: "Change how a project's work lands")
        case .pairingApprove: .approvable(summary: "Pair a new device with this Mac")
        case .invitationCreate: .approvable(summary: "Create an invitation to pair a device")
        case .remoteConfigure: .approvable(summary: "Change remote access")
        case .projectSetTrust: .approvable(summary: "Trust a project's committed commands")
        // #1417 (ADR 0050): approving a project panel lets its folder's program run, like trusting committed commands.
        case .panelTrust(let params): .approvable(summary: "Run the project panel \(quoted(params.panel, or: "a panel"))")
        case .agentSetSettings: .approvable(summary: "Change an agent's permission mode")
        case .sessionCreate(let params) where params.settings?.permissionMode != nil:
            .approvable(summary: "Create a session with its own permission mode")
        case .agentCreate(let params) where params.settings?.permissionMode != nil:
            .approvable(summary: "Add an agent with its own permission mode")
        case .projectUpdateSetting(let params) where params.key == .permissionMode:
            .approvable(summary: "Change a project's default permission mode")
        case .hostSetUserShims(let params):
            .approvable(summary: params.installed ? "Install the xcslot shims for every build you start" : "Remove the xcslot shims")
        // `true` lets agents take the screen for UI tests; nil hands terminals back to the repo's file. `false` only tightens.
        case .projectSetUITestsScreen(let params) where params.allowed != false:
            .approvable(summary: params.allowed == true
                ? "Let this project's UI tests take this Mac's screen" : "Reset where this project's UI tests may run")
        // Retired (#1240): accepted and ignored, nothing to approve.
        case .hostSetSetting(let params) where params.key == HostSettingKey.browserPublicSites: nil
        case .hostSetSetting(let params): .approvable(summary: hostSettingSummary(params.key, params.value))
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
        (new.enabled && !old.enabled) || !Set(new.bind).isSubset(of: Set(old.bind)) || !Set(new.networks).isSubset(of: Set(old.networks))
            || new.port != old.port || (old.invitationOnly && !new.invitationOnly)
    }

    /// Names where remote access will listen: bind entries are validated IP literals and networks canonical
    /// (`RemoteConfigValidator`), never prose.
    static func remoteSummary(old: ResolvedRemote, new: ResolvedRemote) -> String {
        let opens = old.invitationOnly && !new.invitationOnly
        let names = { (remote: ResolvedRemote) in
            remote.bind + remote.networks.map { $0 == RemoteNetwork.tailscale ? "Tailscale" : $0 }
        }
        let (before, after) = (names(old), names(new))
        // Entries not bound before first: the widening is never hidden in "and N more".
        let added = after.filter { !before.contains($0) }
        let place = "\(listing(added + after.filter(before.contains), max: 4)) port \(new.port)"
        if new.enabled && !old.enabled {
            return "Turn on remote access on \(place)" + (opens ? " and let devices without an invitation ask to pair" : "")
        }
        if opens { return "Let devices without an invitation ask to pair" }
        return "Change where remote access listens to \(place)"
    }

    /// The key only when it reads like one: a client picks it, the prompt must not show its prose. The value it is set
    /// to, client-chosen text quoted (`quoted`).
    static func hostSettingSummary(_ key: String, _ value: HostSettingValue) -> String {
        let plain = !key.isEmpty && key.utf8.count <= 64
            && key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || ".-_".unicodeScalars.contains($0) }
        guard plain else { return "Change a host setting" }
        let change: String = switch value {
        case .bool(let on): "to \(on ? "on" : "off")"
        case .int(let number): "to \(number)"
        case .string(let text): "to \(quoted(text, or: "an empty value"))"
        case .strings(let texts): texts.isEmpty ? "to nothing" : "to \(listing(texts.map { quoted($0, or: "an empty value") }, max: 3))"
        case .json(let value): "to \(quoted(PanelProp.text(of: value), or: "an empty value"))"
        case .unset: "back to its default"
        }
        return "Change the host setting \(key) \(change)"
    }

    /// The pending pairing's device and code when `id` names it; else the generic wording (the handler refuses it).
    static func pairingSummary(id: String, pending: PairingInfo?) -> String {
        guard let pending, pending.id == id else { return "Pair a new device with this Mac" }
        return "Pair \(quoted(pending.deviceName ?? "", or: "a new device")) with this Mac (code \(pending.code))"
    }

    /// The first `max` items, comma-joined, then "and N more".
    static func listing(_ items: [String], max: Int) -> String {
        let shown = items.prefix(max).joined(separator: ", ")
        return items.count > max ? "\(shown) and \(items.count - max) more" : shown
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
