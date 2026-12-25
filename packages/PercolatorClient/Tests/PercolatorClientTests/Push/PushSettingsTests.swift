import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct PushSettingsTests {
    /// `test` (#1131) is in none: test pushes are never filtered by group.
    @Test func everyKindButTestIsInExactlyOneGroup() {
        let grouped = NotificationKindGroup.allCases.flatMap(\.kinds)
        #expect(grouped.count == Set(grouped).count)
        #expect(Set(grouped) == Set(NotificationKind.allCases).subtracting([.test]))
    }

    @Test func defaultsAreOnWithAllButTerminal() {
        let settings = PushSettings()
        #expect(settings.enabled)
        #expect(settings.groups == [.needsYou, .finished, .limits])
        #expect(!settings.kinds.contains(.terminal))
        #expect(settings.kinds == NotificationKind.allCases.filter { $0 != .terminal && $0 != .test })
    }

    @Test func storedSettingsSurviveARelaunch() throws {
        let suite = "push-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PushSettingsStore(defaults: defaults)
        store.set(.terminal, on: true)
        store.set(.limits, on: false)
        store.setMuted(true, host: "h1")
        store.value.enabled = false
        let again = PushSettingsStore(defaults: defaults)
        #expect(again.value == PushSettings(enabled: false, groups: [.needsYou, .finished, .terminal], mutedHosts: ["h1"]))
        again.setMuted(false, host: "h1")
        again.forget(host: "h2")
        #expect(PushSettingsStore(defaults: defaults).value.mutedHosts.isEmpty)
    }

    @Test func olderNewerAndHostileStoredValues() throws {
        func decode(_ json: String) throws -> PushSettings { try JSONDecoder().decode(PushSettings.self, from: Data(json.utf8)) }
        #expect(try decode("{}") == PushSettings())
        #expect(try decode(#"{"enabled":false,"groups":["needsYou","future"],"mutedHosts":["a"],"extra":1}"#)
            == PushSettings(enabled: false, groups: [.needsYou], mutedHosts: ["a"]))
        #expect(try decode(#"{"enabled":"yes","groups":7,"mutedHosts":[1]}"#) == PushSettings())
        let suite = "push-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("garbage".utf8), forKey: PushSettingsStore.key)
        #expect(PushSettingsStore(defaults: defaults).value == PushSettings())
    }

    @Test func memoryOnlyStoreKeepsNothing() {
        let store = PushSettingsStore(defaults: nil)
        store.value.enabled = false
        #expect(PushSettingsStore(defaults: nil).value.enabled)
    }

    /// #438: while the app is open, a host notifies the chosen groups' kinds (push on or off), a muted host nothing, and
    /// person approvals follow Needs you.
    @Test func connectedKindsFollowTheGroupsAndTheHostSwitchButNotThePushSwitch() {
        let settings = PushSettings(enabled: false, groups: [.needsYou, .limits], mutedHosts: ["muted"])
        #expect(settings.connectedKinds(host: "loud")
            == [.waiting, .browserApproval, .mergeQueueConsent, .mergeQueuePaused, .mergeQueueReturned, .limitReached, .limitReset])
        #expect(settings.connectedKinds(host: "muted").isEmpty)
        #expect(settings.notifiesPersonApprovals(host: "loud"))
        #expect(!settings.notifiesPersonApprovals(host: "muted"))
        #expect(!PushSettings(groups: [.finished]).notifiesPersonApprovals(host: "loud"))
    }
}
