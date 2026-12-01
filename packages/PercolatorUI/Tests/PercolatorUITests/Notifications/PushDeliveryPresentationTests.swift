import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

/// The words for a device's push state, a test push's outcome and the relay registration (#1131), shared by the Mac's
/// Devices rows and iOS Settings ▸ Notifications.
@Suite(.timeLimit(.minutes(1))) struct PushDeliveryPresentationTests {
    static let en = Locale(identifier: "en_US_POSIX")
    static let now = Date(timeIntervalSince1970: 100_000)

    private func shown(_ push: DevicePush?) -> PushDeliveryPresentation {
        PushDeliveryPresentation(push, now: Self.now, locale: Self.en)
    }

    @Test func aDeviceWithoutARegistrationSaysSo() {
        let shown = shown(nil)
        #expect(shown.title == "Not registered for notifications")
        #expect(shown.detail == nil)
        #expect(!shown.isProblem)
        #expect(!shown.canTest)
    }

    @Test func aRegisteredDeviceNamesItsGroupsAndItsLastDelivery() {
        let never = shown(DevicePush(registered: true, kinds: [.waiting, .browserApproval, .finished], muted: false))
        #expect(never.title == "Registered: Needs You, Finished and Reports")
        #expect(never.detail == "Nothing sent yet")
        #expect(!never.isProblem)
        #expect(never.canTest)

        let ok = shown(DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 3_600, lastResult: .ok))
        #expect(ok.title == "Registered: Needs You")
        #expect(ok.detail == "Last delivered 1 hour ago")
        #expect(!ok.isProblem)

        let justNow = shown(DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 10, lastResult: .ok))
        #expect(justNow.detail == "Last delivered just now")
    }

    @Test func aRegisteredDeviceWithNoKindsOrMutedSaysSo() {
        #expect(shown(DevicePush(registered: true, kinds: [], muted: false)).title == "Registered: nothing chosen")
        let muted = shown(DevicePush(registered: true, kinds: [.waiting], muted: true))
        #expect(muted.title == "Registered, this host muted")
        #expect(muted.canTest)
    }

    @Test func failedDeliveriesAreProblems() {
        let error = shown(DevicePush(
            registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 120, lastResult: .relayError, lastError: "HTTP 500"))
        #expect(error.detail == "Last push failed 2 minutes ago: HTTP 500")
        #expect(error.isProblem)
        let noWords = shown(DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 120, lastResult: .relayError))
        #expect(noWords.detail == "Last push failed 2 minutes ago")
        let timeout = shown(DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 120, lastResult: .timeout))
        #expect(timeout.detail == "Last push got no answer 2 minutes ago")
        #expect(timeout.isProblem)
    }

    @Test func aGoneDeviceIsAProblemUntilItRegistersAgain() {
        let gone = shown(DevicePush(registered: false, kinds: [], muted: false, lastSentAt: Self.now - 60, lastResult: .gone))
        #expect(gone.title == "The relay no longer knows this device")
        #expect(gone.detail == "It registers again the next time it connects.")
        #expect(gone.isProblem)
        #expect(!gone.canTest)
        let again = shown(DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: Self.now - 60, lastResult: .gone))
        #expect(again.detail == "The relay didn't know it 1 minute ago")
        #expect(again.isProblem)
        #expect(again.canTest)
        let unregistered = shown(DevicePush(registered: false, kinds: [], muted: false))
        #expect(unregistered.title == "Not registered for notifications")
        #expect(!unregistered.isProblem)
    }

    @Test(arguments: [
        (PushTestOutcome.ok, "Test notification sent", false),
        (.gone, "The relay no longer knows this device", true),
        (.relayError, "The relay refused it: HTTP 502", true),
        (.timeout, "The relay didn't answer in time", true),
        (.muted, "Not sent: this host is muted on the device", true),
        (.relayNotAllowed, "Not sent: this host doesn't allow the device's relay (push.relays)", true),
        (.notRegistered, "Not sent: the device isn't registered for notifications", true),
        (.unknown, "The host sent it; its answer wasn't understood", true),
    ])
    func eachTestOutcomeHasItsWords(_ outcome: PushTestOutcome, _ text: String, _ problem: Bool) {
        let result = PushTestResult(deviceID: "d", outcome: outcome, error: outcome == .relayError ? "HTTP 502" : nil)
        let shown = PushDeliveryPresentation.test(result, locale: Self.en)
        #expect(shown.text == text)
        #expect(shown.isProblem == problem)
    }

    @Test func aRelayErrorWithoutWordsStillReads() {
        let shown = PushDeliveryPresentation.test(PushTestResult(deviceID: "d", outcome: .relayError), locale: Self.en)
        #expect(shown.text == "The relay refused it")
    }

    @Test func noResultForTheDeviceIsAProblem() {
        let shown = PushDeliveryPresentation.test(nil, locale: Self.en)
        #expect(shown.text == "Not sent: the host has no registration for this device")
        #expect(shown.isProblem)
    }

    @Test func theTestButtonsTitle() {
        #expect(PushDeliveryPresentation.testTitle(locale: Self.en) == "Send Test Notification")
        #expect(PushDeliveryPresentation.sendingTitle(locale: Self.en) == "Sending…")
    }

    @Test func theRelayRegistrationStates() {
        let registered = PushDeliveryPresentation.relay(registeredAt: Self.now - 86_400 * 2, isRegistering: false, now: Self.now, locale: Self.en)
        #expect(registered.text == "Registered with the relay, refreshed 2 days ago")
        #expect(!registered.isProblem)
        let registering = PushDeliveryPresentation.relay(registeredAt: nil, isRegistering: true, now: Self.now, locale: Self.en)
        #expect(registering.text == "Registering with the relay…")
        let none = PushDeliveryPresentation.relay(registeredAt: nil, isRegistering: false, now: Self.now, locale: Self.en)
        #expect(none.text == "Not registered with the relay yet")
        #expect(!none.isProblem)
    }
}

/// The "Send Test Notification" button's state per device (#1131), shared by the Mac and iOS.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PushTestModelTests {
    @Test func aSendShowsSendingThenTheOutcomeForThatDevice() async {
        let model = PushTestModel(locale: PushDeliveryPresentationTests.en)
        let gate = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            await model.send(deviceID: "d-1") { id in
                for await _ in gate.stream { break }
                return [PushTestResult(deviceID: "d-2", outcome: .muted), PushTestResult(deviceID: id, outcome: .ok)]
            }
        }
        _ = await HostFixtures.eventually { model.isSending("d-1") }
        #expect(model.buttonTitle(for: "d-1") == "Sending…")
        #expect(model.buttonTitle(for: "d-2") == "Send Test Notification")
        // A second tap while it runs does nothing.
        await model.send(deviceID: "d-1") { _ in
            Issue.record("sent twice")
            return []
        }
        gate.continuation.yield()
        await task.value
        #expect(!model.isSending("d-1"))
        #expect(model.result(for: "d-1") == PushDeliveryPresentation.Line(text: "Test notification sent", isProblem: false))
        #expect(model.result(for: "d-2") == nil)
    }

    @Test func aRefusalShowsAsAProblem() async {
        let model = PushTestModel(locale: PushDeliveryPresentationTests.en)
        await model.send(deviceID: "d-1") { _ in throw ProtocolError(code: .notFound, message: "This device isn't paired.") }
        #expect(model.result(for: "d-1")?.isProblem == true)
        #expect(model.result(for: "d-1")?.text.contains("isn't paired") == true)
        // A device the host answered nothing for.
        await model.send(deviceID: "d-1") { _ in [] }
        #expect(model.result(for: "d-1") == PushDeliveryPresentation.test(nil, locale: PushDeliveryPresentationTests.en))
    }
}
