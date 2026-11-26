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
        _ devices: [SimulatorDevice], isolation: Bool = true, tool: String, arguments: String = "{}"
    ) async -> (isError: Bool?, text: String?, calls: [FakeToolContext.SimulatorCall]) {
        let context = FakeToolContext()
        await context.setDevices(devices)
        await context.setIsolation(isolation)
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, tool, arguments: arguments)
        let calls = await context.deviceCalls
        await harness.finish()
        return (result.isError, result.text, calls)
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
        #expect(result.text == "2 of this session's simulators are booted (ONE, TWO): pass udid (simulator_list lists them).")
        #expect(result.calls.isEmpty)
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

    @Test func openBootsTheOnlyOwnedSimulator() async {
        let result = await Self.run(
            [Self.foreign, Self.device("OFF", .shutdown, owned: true)], tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.calls == [.open("OFF")])
    }

    @Test func openWithoutAnOwnedSimulatorEnsuresOne() async {
        let result = await Self.run([Self.foreign], tool: "simulator_open", arguments: #"{"reveal": false}"#)
        #expect(result.isError == false)
        #expect(result.calls == [.ensure, .open("NEW-1")])
    }

    @Test(arguments: [SimulatorBootState.booted, .shutdown])
    func openWithSeveralCandidatesNeedsTheUDID(_ state: SimulatorBootState) async {
        let result = await Self.run(
            [Self.device("ONE", state, owned: true), Self.device("TWO", state, owned: true)], tool: "simulator_open")
        #expect(result.isError == true)
        #expect(result.text?.contains("(ONE, TWO): pass udid") == true)
        #expect(result.calls.isEmpty)
    }

    @Test func aRefusedEnsureOpensNothing() async {
        let context = FakeToolContext()
        await context.failNextEnsure(ToolError("no available iOS runtime"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_open")
        #expect(result.isError == true)
        #expect(result.text == "no available iOS runtime")
        #expect(await context.deviceCalls == [.ensure])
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
        await #expect(throws: ToolError("no socket")) { try await context.ensureSimulator() }
    }

    @Test func theUDIDDescriptionNamesBothRules() {
        for tool in [SimulatorTools.open, SimulatorTools.tap] {
            let udid = tool.inputSchema["properties"]?["udid"]?["description"]?.stringValue ?? ""
            #expect(udid.contains("this session's own") && udid.contains("isolation is off"), "\(tool.name): \(udid)")
        }
    }

    @Test func theDescriptionsSayOwnSimulators() {
        for tool in [SimulatorTools.list, SimulatorTools.open] {
            #expect(tool.description.contains("this session's"), "\(tool.name)")
            #expect(!tool.description.contains("the one booted simulator"), "\(tool.name)")
        }
    }
}
