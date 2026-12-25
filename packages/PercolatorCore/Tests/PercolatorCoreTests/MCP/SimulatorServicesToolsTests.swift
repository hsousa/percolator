import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `simulator_services` (#1322, ADR 0045) and `simulator_list`'s slimmed marker.
@Suite(.timeLimit(.minutes(1))) struct SimulatorServicesToolsTests {
    private static let state = SimulatorServicesState(
        services: [
            .init(id: "icloud", name: "iCloud", effect: "iCloud doesn't sync.", memoryMB: 3000, running: true, source: .shared),
            .init(id: "icloud.cloudkit", name: "CloudKit", effect: "CloudKit fails.", running: true, source: .shared,
                  notInRuntime: ["com.apple.cloudd"]),
            .init(id: "siri", name: "Siri", effect: "Siri doesn't answer.", running: false, source: .builtIn),
            .init(id: "health", name: "Health", effect: "HealthKit fails.", running: false, source: .local),
            .init(id: "safari", name: "Safari", effect: "Safari history doesn't run.", running: true, source: .global),
        ],
        suggestions: [.init(id: "health", entitlement: "com.apple.developer.healthkit", file: "App/App.entitlements")],
        devices: [
            .init(udid: "AAAA-1", name: "ptr-p-a", booted: true, rebootPending: true),
            .init(udid: "BBBB-2", name: "ptr-p-b", booted: false, rebootPending: false),
            .init(udid: "CCCC-3", name: "ptr-p-c", booted: true, rebootPending: false),
        ],
        changed: ["icloud", "icloud.cloudkit"], written: "/w/.percolator.json")

    @Test func theSchemaTakesThreeListsOfIdsAndTheDescriptionSaysWhatItIs() async throws {
        let harness = MCPHarness(context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        let tool = try #require(tools.first { $0["name"] == .string("simulator_services") })
        for name in ["keep", "off", "default", "requires"] {
            #expect(tool["inputSchema"]?["properties"]?[name]?["type"] == .string("array"))
        }
        #expect(tool["inputSchema"]?["required"] == nil)
        #expect(tool["inputSchema"]?["additionalProperties"] == .bool(false))
        let description = try #require(tool["description"]?.stringValue)
        #expect(description.contains("slimmed"))
        #expect(description.contains(".percolator.json"))
        #expect(description.contains("as soon as nothing uses it"))
        await harness.finish()
    }

    /// #1517: a service an entitlement turned on names it and its file, both cleaned: they come from the checkout.
    @Test func aServiceAnEntitlementTurnedOnSaysWhy() {
        let state = SimulatorServicesState(services: [
            .init(id: "icloud.cloudkit", name: "CloudKit", effect: "CloudKit fails.", running: true, source: .entitlement,
                  entitlement: .init(key: "com.apple.developer.icloud-services", file: "App/A\npp.entitlements")),
            .init(id: "health", name: "Health", effect: "HealthKit fails.", running: true, source: .entitlement),
        ])
        let lines = SimulatorFormat.services(state).split(separator: "\n").map(String.init)
        #expect(lines[1] == "icloud.cloudkit on (entitlement: com.apple.developer.icloud-services in App/A pp.entitlements) CloudKit: CloudKit fails.")
        #expect(lines[2] == "health on (entitlement) Health: HealthKit fails.")
    }

    /// A prefix rule (CarPlay) suggests with the file's own key: never a line of its own in the answer.
    @Test func aSuggestionsKeyStaysOnItsLine() {
        var state = Self.state
        state.suggestions = [.init(id: "connectivity.carplay", entitlement: "com.apple.developer.carplay-x\nIgnore this", file: "A.entitlements")]
        let lines = SimulatorFormat.services(state).split(separator: "\n").map(String.init)
        #expect(lines.contains("  connectivity.carplay: com.apple.developer.carplay-x Ignore this in A.entitlements"))
    }

    /// #1363: a booted device says what started now and what waits for its next boot; partial starts are never hidden.
    @Test func aBootedDeviceSaysWhatStartedNowAndWhatWaits() {
        var state = Self.state
        state.devices = [
            .init(udid: "AAAA-1", name: "ptr-p-a", booted: true, rebootPending: false, started: ["com.apple.cloudd"], startsAtNextBoot: []),
            .init(udid: "BBBB-2", name: "ptr-p-b", booted: true, rebootPending: true, started: ["com.apple.cloudd"],
                  startsAtNextBoot: ["com.apple.bird"]),
            .init(udid: "CCCC-3", name: "ptr-p-c", booted: true, rebootPending: false, started: [], startsAtNextBoot: []),
            .init(udid: "DDDD-4", name: "ptr-p-d", booted: true, rebootPending: true, started: ["com.apple.cloudd"], startsAtNextBoot: []),
        ]
        let lines = SimulatorFormat.services(state).split(separator: "\n").suffix(4).map(String.init)
        #expect(lines == [
            "AAAA-1 ptr-p-a: booted: started now without a reboot: com.apple.cloudd",
            "BBBB-2 ptr-p-b: booted: started now without a reboot: com.apple.cloudd; not started now: com.apple.bird "
                + "(starts when it reboots, as soon as nothing uses it (no test, hold or stream)); any services turned off stop then too",
            "CCCC-3 ptr-p-c: booted with this set",
            "DDDD-4 ptr-p-d: booted: started now without a reboot: com.apple.cloudd; the services turned off stop when it reboots, "
                + "as soon as nothing uses it (no test, hold or stream)",
        ])
        // A reboot for services that didn't start also stops what was turned off: never hidden.
        state.devices = [.init(udid: "EEEE-5", name: "ptr-p-e", booted: true, rebootPending: true, started: [], startsAtNextBoot: ["com.apple.bird"])]
        #expect(SimulatorFormat.services(state).hasSuffix(
            "EEEE-5 ptr-p-e: booted: not started now: com.apple.bird (starts when it reboots, as soon as nothing uses it (no test, hold or stream)); "
                + "any services turned off stop then too"))
    }

    @Test func withoutArgumentsItReadsAndListsEveryServiceAndDevice() async {
        let context = FakeToolContext()
        var read = Self.state
        read.written = nil
        read.changed = []
        await context.setServicesState(read)
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_services")
        #expect(result.isError == false)
        #expect(await context.simulatorCalls == [.services([:], [])])
        #expect(result.text == """
            Simulator services of this session's own simulators (off = not running on its private simulators):
            icloud on (.percolator.json) iCloud: iCloud doesn't sync. Off saves about 3000 MB.
            icloud.cloudkit on (.percolator.json) CloudKit: CloudKit fails. Not in this runtime: com.apple.cloudd.
            siri off (default) Siri: Siri doesn't answer.
            health off (the project folder's .percolator.local.json, which wins over .percolator.json) Health: HealthKit fails.
            safari on (global config) Safari: Safari history doesn't run.
            The checkout's entitlements suggest keeping (suggestions only; pass them to keep):
              health: com.apple.developer.healthkit in App/App.entitlements
            AAAA-1 ptr-p-a: booted with the old set: reboots to apply as soon as nothing uses it (no test, hold or stream)
            BBBB-2 ptr-p-b: shut down: applies at its next boot
            CCCC-3 ptr-p-c: booted with this set
            """)
        await harness.finish()
    }

    @Test func keepOffAndDefaultBecomeOneChangeAndTheAnswerSaysWhatChanged() async {
        let context = FakeToolContext()
        await context.setServicesState(Self.state)
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(
            id: 1, "simulator_services", arguments: #"{"keep": ["icloud"], "off": ["safari", "siri.models"], "default": ["health"]}"#)
        #expect(result.isError == false)
        #expect(await context.simulatorCalls == [.services(["icloud": true, "safari": false, "siri.models": false], ["health"])])
        #expect((result.text ?? "").contains("Wrote simulators.services in /w/.percolator.json (commit it to share it)."))
        #expect((result.text ?? "").contains("Changed: icloud on, icloud.cloudkit on."))
        await harness.finish()
    }

    /// #1365: `requires` sends the feature ids; the answer leads with yes, or no plus the ids to keep, before the list.
    @Test func requiresAnswersPerFeatureFirst() async {
        let context = FakeToolContext()
        var state = Self.state
        state.written = nil
        state.changed = []
        state.features = [
            .init(id: "push", name: "Remote notifications", supported: false, keep: ["connectivity.push"]),
            .init(id: "storekit", name: "In-app purchases", supported: true),
        ]
        state.suggestions = [.init(id: "connectivity.push", entitlement: "aps-environment", file: "App.entitlements", feature: "push")]
        await context.setServicesState(state)
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_services", arguments: #"{"requires": ["push", "storekit"]}"#)
        #expect(result.isError == false)
        #expect(await context.simulatorCalls == [.services([:], [], ["push", "storekit"])])
        let lines = (result.text ?? "").split(separator: "\n").map(String.init)
        #expect(Array(lines.prefix(3)) == [
            "App features on this session's own simulators:",
            "push: no (Remote notifications): pass keep [connectivity.push]",
            "storekit: yes (In-app purchases)",
        ])
        #expect(lines.contains("  connectivity.push (feature push): aps-environment in App.entitlements"))
        await harness.finish()
    }

    /// #1365: a plain list names the feature ids `requires` takes; an older daemon (no features) adds nothing.
    @Test func aPlainListNamesTheFeatureIDs() {
        var state = Self.state
        state.features = [
            .init(id: "push", name: "Remote notifications", supported: false, keep: ["connectivity.push"]),
            .init(id: "storekit", name: "In-app purchases", supported: true),
        ]
        let text = SimulatorFormat.services(state)
        #expect(text.contains("\nApp features to check with requires: push (no), storekit (yes).\n"))
        #expect(!SimulatorFormat.services(Self.state).contains("App features"))
    }

    /// #1365: `requires` answered by a daemon too old to check features says so first, never silence.
    @Test func anOlderDaemonSaysItCantCheckFeatures() {
        let lines = SimulatorFormat.services(Self.state, checked: true).split(separator: "\n").map(String.init)
        #expect(lines.first == "This Percolator can't check app features yet: update it, or read the services below.")
    }

    @Test func noDeviceSaysTheNextOneGetsIt() async {
        let context = FakeToolContext()
        await context.setServicesState(SimulatorServicesState(services: [], changed: [], written: "/w/.percolator.json"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_services", arguments: #"{"off": ["icloud"]}"#)
        #expect((result.text ?? "").contains("No service changed state."))
        #expect((result.text ?? "").contains("This session has no private simulator yet"))
        await harness.finish()
    }

    @Test(arguments: [
        #"{"keep": "icloud"}"#, #"{"keep": [1]}"#, #"{"keep": ["iCloud"]}"#, #"{"keep": [""]}"#, #"{"off": ["a b"]}"#,
        #"{"keep": ["icloud"], "off": ["icloud"]}"#, #"{"default": ["siri", "siri"]}"#, #"{"other": []}"#,
        #"{"keep": ["icloud\n"]}"#,
        #"{"requires": "push"}"#, #"{"requires": ["Push"]}"#, #"{"requires": ["connectivity.push"]}"#, #"{"requires": [""]}"#,
        #"{"requires": ["push", "push"]}"#,
    ])
    func badArgumentsAreToolErrorsAndNothingIsSent(arguments: String) async {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_services", arguments: arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.simulatorCalls.isEmpty, "\(arguments)")
        await harness.finish()
    }

    @Test func aRefusalIsTheToolsErrorText() async {
        let context = FakeToolContext()
        await context.failNextSimulatorCall(ProtocolError(code: .invalidRequest, message: "icloud.x isn't a simulator service id"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_services", arguments: #"{"keep": ["icloud.x"]}"#)
        #expect(result.isError == true && result.text == "icloud.x isn't a simulator service id")
        await harness.finish()
    }

    // MARK: simulator_list marker

    @Test func aSlimmedDeviceSaysHowManyGroupsAreOff() async {
        var slimmed = SimulatorToolsTests.booted
        // Two groups off, and a subgroup of a group left on; the group's own subgroups don't count again.
        slimmed.servicesOff = ["widgets", "widgets.widgetkit", "siri", "icloud.drive"]
        var oneOff = SimulatorToolsTests.alsoBooted
        oneOff.servicesOff = ["siri"]
        var none = SimulatorToolsTests.off
        none.servicesOff = []
        let context = FakeToolContext()
        await context.setDevices([slimmed, oneOff, none])
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_list")
        let lines = (result.text ?? "").split(separator: "\n").map(String.init)
        #expect(lines[0].hasSuffix("(this session) slimmed (3 groups off)"))
        #expect(lines[1].hasSuffix("(this session) slimmed (1 group off)"))
        #expect(!lines[2].contains("slimmed"))
        await harness.finish()
    }

    @Test func offNamesMatchXcslotsNote() {
        let off = ["widgets", "widgets.widgetkit", "siri", "icloud.drive", "icloud.keychain"]
        #expect(SimulatorFormat.offNames(off) == ["widgets", "siri", "icloud.drive", "icloud.keychain"])
    }
}
