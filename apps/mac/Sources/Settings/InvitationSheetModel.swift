import Foundation
import PercolatorProtocol

/// What the pair-a-device sheet shows: the open invitation (QR, link, countdown, the routes it tries), or how the
/// last one ended. Pure: the sheet feeds it `DaemonStore.invitation`, `invitationResult` and the clock. The host's
/// word is final: its `invitation.result` wins; a passed `expiresAt` only shows Expired meanwhile, and New code still
/// works.
struct InvitationSheetModel: Equatable {
    enum State: Equatable {
        /// No invitation yet (being created, or refused).
        case none
        case waiting
        /// `deviceName` is nil when the host sent none.
        case paired(deviceName: String?)
        case expired
        case cancelled
    }

    let invitation: Invitation?
    let state: State
    private let remaining: Int?

    init(invitation: Invitation?, result: InvitationResult?, now: Date) {
        self.invitation = invitation
        remaining = invitation.map { max(0, Int(ceil($0.expiresAt.timeIntervalSince(now)))) }
        if let result {
            state = switch result.outcome {
            case .paired: .paired(deviceName: result.device?.name)
            case .expired: .expired
            case .cancelled: .cancelled
            }
        } else if let invitation {
            state = invitation.expiresAt <= now ? .expired : .waiting
        } else {
            state = .none
        }
    }

    var link: String? { invitation?.link }

    /// "4:32", clamped at "0:00".
    var countdown: String? {
        remaining.map { String(format: "%d:%02d", $0 / 60, $0 % 60) }
    }

    /// "Tries: 192.168.1.20:7420 → 100.64.0.2:7420" (schemes stripped); nil without routes.
    var triesText: String? {
        guard let urls = invitation?.urls, !urls.isEmpty else { return nil }
        return String(localized: "Tries: \(urls.map(Self.stripScheme).joined(separator: " → "))")
    }

    static func stripScheme(_ url: String) -> String {
        var text = url
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// What the sheet shows, given whether a create is running and how the last one failed.
    enum Phase: Equatable {
        case error(String)
        case code
        case result
        case creating
        /// Nothing is open and nothing is being made: say so, offer New code / Close.
        case empty
    }

    func phase(isCreating: Bool, createError: String?) -> Phase {
        // An open code stays visible (the sheet shows `createError` with it) so the QR and Copy link agree.
        if showsCode, link != nil { return .code }
        if let createError { return .error(createError) }
        // A create is running: the end of the code it replaces (cancelled, expired) is not news.
        if isCreating, !state.isPaired { return .creating }
        if resultTitle != nil { return .result }
        return isCreating ? .creating : .empty
    }

    /// Copy link and the QR make sense only while the code can still be used.
    var showsCode: Bool { state == .waiting }

    var resultTitle: String? {
        switch state {
        case .paired(let name?): String(localized: "\(name) is paired.")
        case .paired(nil): String(localized: "The device is paired.")
        case .expired: String(localized: "This code expired.")
        case .cancelled: String(localized: "This code was cancelled.")
        case .none, .waiting: nil
        }
    }

    var resultDetail: String? {
        switch state {
        case .paired: String(localized: "Not you? Revoke it in Devices.")
        case .expired, .cancelled: String(localized: "Make a new code to pair a device.")
        case .none, .waiting: nil
        }
    }

    static let warning = String(localized: """
        One use, 5 minutes. Whoever pairs gets full access to this Mac: agents, terminals, git. Don't post the QR or link.
        """)
}

extension InvitationSheetModel.State {
    var isPaired: Bool {
        if case .paired = self { true } else { false }
    }
}
