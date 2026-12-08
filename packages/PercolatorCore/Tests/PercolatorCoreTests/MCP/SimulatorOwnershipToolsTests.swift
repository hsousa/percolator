import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorMCPKit

/// Which device an omitted `udid` means (#1017, ADR 0027): only the session checkout's own, unless isolation is off.
@Suite(.timeLimit(.minutes(1))) struct SimulatorOwnershipToolsTests {
    private static func device(_ udid: String, _ state: SimulatorBootState, owned: Bool = false) -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: "iPhone", runtime: "iOS 27.0", state: state, isAvailable: true, ownedBySession: owned ? true : nil)
    }

    private static let foreign = device("FOREIGN", .booted)

    private static func run(
        _ devices: [SimulatorDevice], isolation: Bool = true, current: String? = nil, tool: String, arguments: String = "{}"
    ) async -> (isError: Bool?, text: String?, calls: [FakeToolContext.SimulatorCall], current: String?) {
        let context = FakeToolContext()
        await context.setDevices(devices)
        await context.setIsolation(isolation)
        await context.setCurrentSimulator(current)
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, tool, arguments: arguments)
        let calls = await context.deviceCalls
        let after = await context.currentSimulator()
        await harness.finish()
        return (result.isError, result.text, calls, after)
    }

    @Test func theSessionsBootedSimulatorIsPickedOverAnotherSessions() async {
        let result = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true), Self.device("OFF", .shutdown, owned: true)],
            tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.isError == false)
        #expect(result.calls == [.button("MINE", .home)])
    }

    @Test(arguments: [[SimulatorDevice](), [SimulatorOwnershipToolsTests.foreign]])
    func anotherSessionsBootedSimulatorIsNeverPicked(_ devices: [SimulatorDevice]) async {
        let result = await Self.run(devices + [Self.device("OFF", .shutdown, owned: true)], tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.isError == true)
        #expect(result.text == "No simulator of this session is booted. Call simulator_open (no udid) to open this session's.")
        #expect(result.calls.isEmpty)
    }

    @Test func severalOwnedBootedSimulatorsNeedTheUDID() async {
        let result = await Self.run(
            [Self.foreign, Self.device("ONE", .booted, owned: true), Self.device("TWO", .booted, owned: true)],
            tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.isError == true)
        #expect(result.text == """
            2 of this session's simulators are booted and none is current: pass udid, or call simulator_open with one's \
            udid or type to make it current.
            ONE iPhone (iOS 27.0) Booted (this session)
            TWO iPhone (iOS 27.0) Booted (this session)
            """)
        #expect(result.calls.isEmpty)
    }

    // MARK: the current simulator (#1256)

    @Test func anOmittedUDIDUsesTheCurrentSimulator() async {
        let result = await Self.run(
            [Self.device("ONE", .booted, owned: true), Self.device("TWO", .booted, owned: true)], current: "TWO",
            tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.calls == [.button("TWO", .home)])
        #expect(result.current == "TWO")
    }

    @Test func aCurrentSimulatorThatIsNotBootedSaysSo() async {
        let result = await Self.run(
            [Self.device("ONE", .booted, owned: true), Self.device("OFF", .shutdown, owned: true)], current: "OFF",
            tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.isError == true)
        #expect(result.text == """
            This session's current simulator (OFF) isn't booted: call simulator_open without udid to boot it, or pass udid.
            """)
        #expect(result.calls.isEmpty)
    }

    /// Deleted, expired or no longer the checkout's: forgotten, and the one booted own simulator becomes current.
    @Test func aCurrentSimulatorNoLongerOwnedIsForgotten() async {
        let result = await Self.run(
            [Self.device("GONE", .booted), Self.device("MINE", .booted, owned: true)], current: "GONE",
            tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(result.calls == [.button("MINE", .home)])
        #expect(result.current == "MINE")
    }

    @Test func openingMakesASimulatorCurrent() async {
        let context = FakeToolContext()
        await context.setDevices([Self.device("MINE", .booted, owned: true)])
        let harness = MCPHarness(context: context)
        let opened = await harness.callTool(id: 1, "simulator_open", arguments: #"{"type": "iPhone Duo", "reveal": false}"#)
        #expect(opened.text?.hasSuffix(" \(SimulatorTools.nowCurrent)") == true, "\(opened.text ?? "")")
        #expect(await context.currentSimulator() == "NEW-1")
        _ = await harness.callTool(id: 2, "simulator_button", arguments: #"{"button": "home"}"#)
        let byUDID = await harness.callTool(id: 3, "simulator_open", arguments: #"{"udid": "MINE", "reveal": false}"#)
        #expect(byUDID.text?.hasSuffix(SimulatorTools.nowCurrent) == true)
        _ = await harness.callTool(id: 4, "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(await context.deviceCalls == [
            .ensure("iPhone Duo"), .open("NEW-1"), .button("NEW-1", .home), .open("MINE"), .button("MINE", .home),
        ])
        await harness.finish()
    }

    @Test func openWithoutArgumentsReopensTheCurrentSimulator() async {
        let result = await Self.run(
            [Self.device("ON", .booted, owned: true), Self.device("DUO", .shutdown, owned: true)], current: "DUO",
            tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.calls == [.open("DUO")])
    }

    @Test func theListMarksTheCurrentSimulator() async {
        let result = await Self.run(
            [Self.device("ONE", .booted, owned: true), Self.device("TWO", .shutdown, owned: true)], current: "TWO", tool: "simulator_list")
        #expect(result.text == "ONE iPhone (iOS 27.0) Booted (this session)\nTWO iPhone (iOS 27.0) Shutdown (this session, current)")
    }

    // MARK: shared simulators (#1256)

    @Test func actingOnASharedUDIDSaysSo() async {
        let result = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true)], current: "MINE", tool: "simulator_button",
            arguments: #"{"button": "home", "udid": "FOREIGN"}"#)
        #expect(result.text == "Pressed home on FOREIGN.\n\(SimulatorTools.sharedNote("FOREIGN"))")
        #expect(SimulatorTools.sharedNote("FOREIGN").contains("simulator_open with type"))
        #expect(result.current == "MINE", "a shared device never becomes current")
    }

    @Test func openingASharedUDIDSaysSoAndLeavesTheCurrentOne() async {
        let result = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true)], current: "MINE", tool: "simulator_open",
            arguments: #"{"udid": "FOREIGN", "reveal": false}"#)
        #expect(result.text?.hasSuffix("tab (simulator:sim-FOREIGN).\n\(SimulatorTools.sharedNote("FOREIGN"))") == true, "\(result.text ?? "")")
        #expect(result.current == "MINE")
    }

    @Test func anOwnedUDIDOrIsolationOffGetsNoNote() async {
        let owned = await Self.run(
            [Self.device("MINE", .booted, owned: true)], tool: "simulator_button", arguments: #"{"button": "home", "udid": "MINE"}"#)
        #expect(owned.text == "Pressed home on MINE.")
        let off = await Self.run([Self.foreign], isolation: false, tool: "simulator_button", arguments: #"{"button": "home", "udid": "FOREIGN"}"#)
        #expect(off.text == "Pressed home on FOREIGN.")
    }

    /// The note is best effort: an unreadable list never fails the call it follows.
    @Test func anUnreadableListLeavesTheNoteOut() async {
        let context = FakeToolContext()
        await context.failLists(ToolError("daemon unreachable"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_button", arguments: #"{"button": "home", "udid": "FOREIGN"}"#)
        #expect(result.isError == false)
        #expect(result.text == "Pressed home on FOREIGN.")
        await harness.finish()
    }

    @Test func anExplicitUDIDWinsOverOwnership() async {
        let result = await Self.run([Self.foreign], tool: "simulator_button", arguments: #"{"button": "home", "udid": "FOREIGN"}"#)
        #expect(result.calls == [.button("FOREIGN", .home)])
    }

    @Test func isolationOffKeepsTheSingleBootedRule() async {
        let one = await Self.run([Self.foreign], isolation: false, tool: "simulator_button", arguments: #"{"button": "home"}"#)
        #expect(one.calls == [.button("FOREIGN", .home)])
        let two = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true)], isolation: false, tool: "simulator_button",
            arguments: #"{"button": "home"}"#)
        #expect(two.text == "2 simulators are booted (FOREIGN, MINE): pass udid (simulator_list lists them).")
        let open = await Self.run([Self.device("MINE", .shutdown, owned: true)], isolation: false, tool: "simulator_open")
        #expect(open.isError == true)
        #expect(open.text?.hasPrefix("No simulator is booted.") == true)
        #expect(open.calls.isEmpty)
    }

    @Test func openUsesTheOwnedBootedSimulator() async {
        let result = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true), Self.device("OFF", .shutdown, owned: true)],
            tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.calls == [.open("MINE")])
    }

    /// #1256: with no current one and none booted, the session's default-type simulator (xcslot reuses it when it exists).
    @Test func openWithNothingBootedOpensTheDefault() async {
        let result = await Self.run(
            [Self.foreign, Self.device("OFF", .shutdown, owned: true)], tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.calls == [.ensure(nil), .open("NEW-1")])
        #expect(result.current == "NEW-1")
    }

    @Test func openWithoutAnOwnedSimulatorEnsuresOne() async {
        let result = await Self.run([Self.foreign], tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.isError == false)
        #expect(result.calls == [.ensure(nil), .open("NEW-1")])
    }

    @Test func openWithSeveralBootedAndNoCurrentNeedsTheUDID() async {
        let result = await Self.run(
            [Self.device("ONE", .booted, owned: true), Self.device("TWO", .booted, owned: true)], tool: "simulator_open")
        #expect(result.isError == true)
        #expect(result.text?.hasPrefix("2 of this session's simulators are booted and none is current") == true)
        #expect(result.calls.isEmpty)
    }

    /// #1104: `type` opens the session's own simulator of that type (xcslot creates and registers it when absent),
    /// whatever else the session owns or has booted.
    @Test func openWithATypeEnsuresThatType() async {
        let result = await Self.run(
            [Self.foreign, Self.device("MINE", .booted, owned: true)], tool: "simulator_open",
            arguments: #"{"type": " iPhone Duo ", "reveal": false}"#)
        #expect(result.isError == false)
        #expect(result.calls == [.ensure("iPhone Duo"), .open("NEW-1")])
        #expect(result.text?.hasPrefix("Opened NEW-1 ptr-x-iPhone (iOS 27.0)") == true)
    }

    @Test(arguments: [
        (#"{"type": "iPhone Duo", "udid": "MINE"}"#, "pass udid or type, not both"),
        (#"{"type": ""}"#, "type must be a device type name, such as iPhone Duo"),
        (#"{"type": "iPhone\nDuo"}"#, "type must be a device type name, such as iPhone Duo"),
        (#"{"type": 3}"#, "type must be a string"),
    ])
    func aBadTypeSendsNothing(_ arguments: String, _ message: String) async {
        let result = await Self.run([Self.device("MINE", .booted, owned: true)], tool: "simulator_open", arguments: arguments)
        #expect(result.isError == true)
        #expect(result.text == message)
        #expect(result.calls.isEmpty)
    }

    @Test func aTooLongTypeSendsNothing() async {
        let long = String(repeating: "x", count: SimulatorTools.maxTypeLength + 1)
        let result = await Self.run([], tool: "simulator_open", arguments: #"{"type": "\#(long)"}"#)
        #expect(result.text == "type must be a device type name, such as iPhone Duo")
        #expect(result.calls.isEmpty)
    }

    @Test func aTypeNeedsIsolation() async {
        let result = await Self.run([Self.foreign], isolation: false, tool: "simulator_open", arguments: #"{"type": "iPhone Duo"}"#)
        #expect(result.isError == true)
        #expect(result.text == """
            type needs simulator isolation (Settings > Simulators), which is off on this Mac: pass the udid of a simulator \
            from simulator_list.
            """)
        #expect(result.calls.isEmpty)
    }

    /// xcslot's refusal of an unknown type (it names the valid ones) is the answer.
    @Test func anUnknownTypeIsXcslotsAnswer() async {
        let context = FakeToolContext()
        await context.failNextEnsure(ToolError("no simulator device type named 'Nokia'; device types: iPhone 17, iPhone Duo"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_open", arguments: #"{"type": "Nokia"}"#)
        #expect(result.isError == true)
        #expect(result.text == "no simulator device type named 'Nokia'; device types: iPhone 17, iPhone Duo")
        #expect(await context.deviceCalls == [.ensure("Nokia")])
        await harness.finish()
    }

    @Test func openDescribesTypeInsteadOfSimctl() {
        let description = SimulatorTools.open.description
        #expect(description.contains("type"))
        #expect(description.contains("Never create one with simctl"))
        let type = SimulatorTools.open.inputSchema["properties"]?["type"]?["description"]?.stringValue ?? ""
        #expect(type.contains("iPhone Duo"))
    }

    @Test func aRefusedEnsureOpensNothing() async {
        let context = FakeToolContext()
        await context.failNextEnsure(ToolError("no available iOS runtime"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_open")
        #expect(result.isError == true)
        #expect(result.text == "no available iOS runtime")
        #expect(await context.deviceCalls == [.ensure(nil)])
        await harness.finish()
    }

    @Test func closeStillNeedsTheUDID() async {
        let result = await Self.run([Self.device("MINE", .booted, owned: true)], tool: "simulator_close")
        #expect(result.isError == true)
        #expect(result.calls.isEmpty)
    }

    @Test func theListMarksTheSessionsSimulators() async {
        let result = await Self.run([Self.foreign, Self.device("MINE", .booted, owned: true)], tool: "simulator_list")
        #expect(result.text == "FOREIGN iPhone (iOS 27.0) Booted\nMINE iPhone (iOS 27.0) Booted (this session)")
    }

    @Test func anUnavailableContextRefusesBoth() async {
        let context = UnavailableContext(message: "no socket")
        await #expect(throws: ToolError("no socket")) { try await context.simulatorIsolation() }
        await #expect(throws: ToolError("no socket")) { try await context.ensureSimulator(type: nil) }
        await #expect(throws: ToolError("no socket")) { _ = try await context.simulatorRotate(udid: "U", direction: .left, orientation: nil) }
        await #expect(throws: ToolError("no socket")) { try await context.simulatorRecover(udid: "U") }
        await #expect(throws: ToolError("no socket")) { try await context.eraseSimulator(udid: "U") }
        await #expect(throws: ToolError("no socket")) { _ = try await context.keepSimulator(udid: nil, minutes: nil) }
        await context.setCurrentSimulator("U")
        #expect(await context.currentSimulator() == nil, "nothing to remember without a daemon")
    }

    @Test func theUDIDDescriptionNamesBothRules() {
        for tool in [SimulatorTools.open, SimulatorTools.tap] {
            let udid = tool.inputSchema["properties"]?["udid"]?["description"]?.stringValue ?? ""
            #expect(udid.contains("this session's own") && udid.contains("isolation is off"), "\(tool.name): \(udid)")
            #expect(udid.contains("current") && udid.contains("opened last"), "\(tool.name): \(udid)")
        }
    }

    @Test func theDescriptionsSayOwnSimulators() {
        for tool in [SimulatorTools.list, SimulatorTools.open] {
            #expect(tool.description.contains("this session's"), "\(tool.name)")
            #expect(!tool.description.contains("the one booted simulator"), "\(tool.name)")
        }
    }
}
