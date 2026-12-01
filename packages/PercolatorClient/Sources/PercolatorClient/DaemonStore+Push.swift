import Foundation
import PercolatorProtocol

/// What this phone wants the host to hold (#1128).
public enum PushWanted: Equatable, Sendable {
    /// Nothing decided yet (no relay id): nothing is sent, the host keeps what it has.
    case unknown
    /// Push off for this host: `push.unregister` once per link.
    case off
    case on(PushRegisterParams)
}

/// The host's answer to the phone's push registration, shown on that host's row.
public enum PushHostState: Equatable, Sendable {
    /// Push off, or nothing sent yet.
    case off
    /// Sent, unanswered (or not connected yet).
    case pending
    case registered
    /// The host refuses the relay (`pushRelayNotAllowed`): its `push.relays` doesn't list it. Holds the host's message.
    case relayRefused(String)
    /// Any other failure, with its text.
    case failed(String)

    public var isProblem: Bool {
        switch self {
        case .relayRefused, .failed: true
        case .off, .pending, .registered: false
        }
    }
}

/// The store's push registration state (`DaemonStore.push`).
struct PushSync {
    var wanted = PushWanted.unknown
    /// The last wish sent, on which link (`linkGeneration`); a refusal isn't retried until the wish or the link changes.
    var sent: (link: Int, wanted: PushWanted)?
    /// The sync in flight; each waits for the last, so the host gets wishes in order.
    var tail: Task<Void, Never>?
}

/// Push registration with one host (ADR 0033, #1128): `push.register` on every connect and whenever the wish changes,
/// `push.unregister` when push is off for the host.
extension DaemonStore {
    public func setPush(_ wanted: PushWanted) {
        guard wanted != push.wanted else { return }
        push.wanted = wanted
        switch wanted {
        // A refusal stays shown until the host answers the new wish.
        case .on: if !pushState.isProblem { pushState = .pending }
        case .off, .unknown: pushState = .off
        }
        syncPush()
    }

    /// Queues one sync behind the previous (newest wish wins when its turn comes). Runs after each `adopt`.
    func syncPush() {
        let previous = push.tail
        push.tail = Task { [weak self] in
            await previous?.value
            await self?.sendPush()
        }
    }

    /// Test seam: returns once every queued sync ran.
    func pushSettled() async {
        while let tail = push.tail {
            await tail.value
            if push.tail == tail { return }
        }
    }

    private func sendPush() async {
        let wanted = push.wanted
        guard let link, wanted != .unknown else { return }
        let generation = linkGeneration
        if let sent = push.sent, sent.link == generation, sent.wanted == wanted { return }
        push.sent = (generation, wanted)
        let request: Request = switch wanted {
        case .on(let params): .pushRegister(params)
        case .off, .unknown: .pushUnregister
        }
        let state: PushHostState
        do {
            switch try await link.request(request) {
            case .accepted:
                state = if case .on = wanted { .registered } else { .off }
            case .failure(let error) where error.code == .pushRelayNotAllowed:
                state = .relayRefused(error.message)
            case .failure(let error):
                state = .failed(error.message)
            default:
                state = .failed(ClientError.unexpectedResponse.localizedDescription)
            }
        } catch {
            // The link went: the next one sends again.
            push.sent = nil
            return
        }
        // A newer wish was set meanwhile: its own sync shows its answer.
        guard push.wanted == wanted, linkGeneration == generation else { return }
        if case .off = wanted, state.isProblem { pushState = .off } else { pushState = state }
    }
}

/// Push status and test pushes (#1131).
extension DaemonStore {
    /// The device this connection came from, as the host lists it (`Device.isCurrent`); nil on a local link or before
    /// the list arrives.
    public var currentDevice: Device? { devices.first { $0.isCurrent == true } }

    /// `push.test`: the host sends a test notification to device `deviceID` (nil: every push-registered one) and answers
    /// each one's outcome. Throws the host's refusal (`notFound` for an unknown device).
    public func sendPushTest(deviceID: String?) async throws -> [PushTestResult] {
        guard case .pushTest(let results) = try await send(.pushTest(PushTestParams(deviceID: deviceID))) else {
            throw ClientError.unexpectedResponse
        }
        return results
    }
}
