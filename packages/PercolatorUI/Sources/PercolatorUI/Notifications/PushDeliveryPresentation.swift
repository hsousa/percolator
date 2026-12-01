import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A device's push state as its host lists it (`Device.push`, #1131): the Mac's Devices rows and the iOS Settings ▸
/// Notifications host rows say the same. Also a `push.test` outcome and the phone's relay registration. Pure.
public struct PushDeliveryPresentation: Equatable, Sendable {
    public let title: String
    /// The last delivery (or that nothing was sent); nil when the device isn't registered.
    public let detail: String?
    public let isProblem: Bool
    /// "Send Test Notification" is offered (the host holds a registration).
    public let canTest: Bool

    public init(_ push: DevicePush?, now: Date = .now, locale: Locale = .current) {
        guard let push, push.registered else {
            if push?.lastResult == .gone {
                title = String(localized: "The relay no longer knows this device", bundle: #bundle, locale: locale)
                detail = String(localized: "It registers again the next time it connects.", bundle: #bundle, locale: locale)
                isProblem = true
            } else {
                title = String(localized: "Not registered for notifications", bundle: #bundle, locale: locale)
                detail = nil
                isProblem = false
            }
            canTest = false
            return
        }
        if push.muted {
            title = String(localized: "Registered, this host muted", bundle: #bundle, locale: locale)
        } else {
            let groups = NotificationKindGroup.allCases.filter { group in group.kinds.contains(where: push.kinds.contains) }
            title = groups.isEmpty
                ? String(localized: "Registered: nothing chosen", bundle: #bundle, locale: locale)
                : String(localized: "Registered: \(groups.map { $0.title(locale: locale) }.joined(separator: ", "))", bundle: #bundle, locale: locale)
        }
        canTest = true
        guard let result = push.lastResult, let sentAt = push.lastSentAt else {
            detail = String(localized: "Nothing sent yet", bundle: #bundle, locale: locale)
            isProblem = false
            return
        }
        let when = Self.ago(sentAt, now: now, locale: locale)
        switch result {
        case .ok:
            detail = String(localized: "Last delivered \(when)", bundle: #bundle, locale: locale)
            isProblem = false
        case .relayError:
            let failed = String(localized: "Last push failed \(when)", bundle: #bundle, locale: locale)
            detail = push.lastError.map { "\(failed): \($0)" } ?? failed
            isProblem = true
        case .timeout:
            detail = String(localized: "Last push got no answer \(when)", bundle: #bundle, locale: locale)
            isProblem = true
        case .gone:
            // Registered again since the relay said gone: shown until the next push says otherwise.
            detail = String(localized: "The relay didn't know it \(when)", bundle: #bundle, locale: locale)
            isProblem = true
        }
    }

    /// One line: a test push's outcome, or the relay registration.
    public struct Line: Equatable, Sendable {
        public let text: String
        public let isProblem: Bool

        public init(text: String, isProblem: Bool) {
            self.text = text
            self.isProblem = isProblem
        }
    }

    /// A `push.test` outcome for one device; nil = the host answered nothing for it (no registration).
    public static func test(_ result: PushTestResult?, locale: Locale = .current) -> Line {
        guard let result else {
            return Line(text: String(localized: "Not sent: the host has no registration for this device", bundle: #bundle, locale: locale), isProblem: true)
        }
        switch result.outcome {
        case .ok:
            return Line(text: String(localized: "Test notification sent", bundle: #bundle, locale: locale), isProblem: false)
        case .gone:
            return Line(text: String(localized: "The relay no longer knows this device", bundle: #bundle, locale: locale), isProblem: true)
        case .relayError:
            let refused = String(localized: "The relay refused it", bundle: #bundle, locale: locale)
            return Line(text: result.error.map { "\(refused): \($0)" } ?? refused, isProblem: true)
        case .timeout:
            return Line(text: String(localized: "The relay didn't answer in time", bundle: #bundle, locale: locale), isProblem: true)
        case .muted:
            return Line(text: String(localized: "Not sent: this host is muted on the device", bundle: #bundle, locale: locale), isProblem: true)
        case .relayNotAllowed:
            return Line(
                text: String(localized: "Not sent: this host doesn't allow the device's relay (push.relays)", bundle: #bundle, locale: locale),
                isProblem: true)
        case .notRegistered:
            return Line(
                text: String(localized: "Not sent: the device isn't registered for notifications", bundle: #bundle, locale: locale),
                isProblem: true)
        case .unknown:
            return Line(text: String(localized: "The host sent it; its answer wasn't understood", bundle: #bundle, locale: locale), isProblem: true)
        }
    }

    public static func testTitle(locale: Locale = .current) -> String {
        String(localized: "Send Test Notification", bundle: #bundle, locale: locale)
    }

    public static func sendingTitle(locale: Locale = .current) -> String {
        String(localized: "Sending…", bundle: #bundle, locale: locale)
    }

    /// The phone's registration with the relay (`PushRelayRegistration`): when it was last refreshed. A failure shows as
    /// `PushStatusPresentation.relayFailed` (with its Try Again) instead.
    public static func relay(registeredAt: Date?, isRegistering: Bool, now: Date = .now, locale: Locale = .current) -> Line {
        if isRegistering {
            return Line(text: String(localized: "Registering with the relay…", bundle: #bundle, locale: locale), isProblem: false)
        }
        guard let registeredAt else {
            return Line(text: String(localized: "Not registered with the relay yet", bundle: #bundle, locale: locale), isProblem: false)
        }
        let when = ago(registeredAt, now: now, locale: locale)
        return Line(text: String(localized: "Registered with the relay, refreshed \(when)", bundle: #bundle, locale: locale), isProblem: false)
    }

    /// "just now" under a minute, else "2 minutes ago".
    static func ago(_ date: Date, now: Date, locale: Locale) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return String(localized: "just now", bundle: #bundle, locale: locale) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// "Send Test Notification" per device (#1131): one send at a time per device, then its outcome until the next send.
/// The Mac's Devices rows and iOS Settings ▸ Notifications hold one each.
@MainActor @Observable
public final class PushTestModel {
    private var sending: Set<String> = []
    private var results: [String: PushDeliveryPresentation.Line] = [:]
    @ObservationIgnored private let locale: Locale

    public init(locale: Locale = .current) {
        self.locale = locale
    }

    public func isSending(_ deviceID: String) -> Bool { sending.contains(deviceID) }

    public func result(for deviceID: String) -> PushDeliveryPresentation.Line? { results[deviceID] }

    public func buttonTitle(for deviceID: String) -> String {
        isSending(deviceID) ? PushDeliveryPresentation.sendingTitle(locale: locale) : PushDeliveryPresentation.testTitle(locale: locale)
    }

    /// Asks for a test to `deviceID` through `send` (`DaemonStore.sendPushTest`); ignored while one to it runs.
    public func send(deviceID: String, through send: (String) async throws -> [PushTestResult]) async {
        guard sending.insert(deviceID).inserted else { return }
        results[deviceID] = nil
        defer { sending.remove(deviceID) }
        do {
            let answered = try await send(deviceID)
            results[deviceID] = PushDeliveryPresentation.test(answered.first { $0.deviceID == deviceID }, locale: locale)
        } catch {
            results[deviceID] = PushDeliveryPresentation.Line(text: ErrorMessage.text(for: error), isProblem: true)
        }
    }
}
