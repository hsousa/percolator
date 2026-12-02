import Foundation
import PercolatorProtocol

/// `push.register`/`push.unregister` (#1125, ADR 0033): a paired phone tells this host how to push to it.
extension RemoteService {
    /// The answer to a push request from a connection that isn't a paired device (local, tool).
    static func pushNeedsDevice(_ request: Request) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "\(request.method) is only accepted from a paired device")
    }

    /// Stores device `deviceID`'s registration, replacing any earlier one; `devices` is published when what it shows
    /// changed. A relay outside `push.relays` -> `pushRelayNotAllowed`, a malformed relay, id or key -> `invalidRequest`;
    /// nothing is stored either way.
    func registerPush(_ params: PushRegisterParams, device deviceID: String) async throws {
        guard let relay = PushRelay.origin(params.relay) else {
            throw ProtocolError(code: .invalidRequest, message: "The push relay isn't an https origin.")
        }
        guard pushRelays().contains(relay) else {
            throw ProtocolError(
                code: .pushRelayNotAllowed,
                message: "This host doesn't push through \(relay). Add it to push.relays in the host's config.json."
            )
        }
        guard PushRelay.isDeviceID(params.id) else { throw ProtocolError(code: .invalidRequest, message: "The push device id isn't valid.") }
        guard let key = params.keyBytes else { throw ProtocolError(code: .invalidRequest, message: "A push key is 32 bytes.") }
        var kinds: [NotificationKind] = []
        for kind in params.kinds where !kinds.contains(kind) { kinds.append(kind) }
        let registration = PushRegistration(relay: relay, id: params.id, key: key, kinds: kinds, muted: params.muted, registeredAt: Date())
        if try await devices.registerPush(registration, id: deviceID) { await publishDevices() }
    }

    /// The relay answered 404/410 for relay device `relayID` (#1126): drops device `deviceID`'s registration if it still
    /// names it (the phone registers again on its next connect). A failed save keeps it: the next 404/410 tries again.
    func forgetPush(device deviceID: String, relayID: String) async {
        if (try? await devices.forgetPush(id: deviceID, relayID: relayID)) == true { await publishDevices() }
    }

    /// What came of the last push to device `deviceID` at relay device `relayID` (#1131): stored on its row (while its
    /// registration still names `relayID`) and published with `devices`.
    func recordPushDelivery(_ delivery: PushDelivery, device deviceID: String, relayID: String) async {
        if await devices.recordPushDelivery(delivery, id: deviceID, relayID: relayID) { await publishDevices() }
    }

    /// The ids of the devices with a live adopted connection (`Device.connected`).
    nonisolated func connectedDeviceIDs() -> Set<String> {
        connectedDevicesProvider()?() ?? []
    }

    /// The ids of the devices with a live adopted connection that hasn't reported `background` (#1196): a phone in the
    /// foreground, which pushes skip.
    nonisolated func foregroundDeviceIDs() -> Set<String> {
        foregroundDevicesProvider()?() ?? []
    }

    /// Drops device `deviceID`'s registration (none: nothing to do).
    func unregisterPush(device deviceID: String) async throws {
        if try await devices.unregisterPush(id: deviceID) { await publishDevices() }
    }
}

extension DaemonServer {
    /// A remote connection's `push.register`/`push.unregister`, for the device it was admitted as.
    static func push(_ request: Request, remote: RemoteService?, deviceID: String?) async -> Response {
        guard let remote, let deviceID else { return .failure(RemoteService.pushNeedsDevice(request)) }
        do {
            switch request {
            case .pushRegister(let params): try await remote.registerPush(params, device: deviceID)
            case .pushUnregister: try await remote.unregisterPush(device: deviceID)
            default: return .failure(RemoteService.pushNeedsDevice(request))
            }
            return .accepted
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: "The push registration wasn't saved."))
        }
    }
}
