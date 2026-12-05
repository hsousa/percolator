import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit

/// `simulator_rotate`, `simulator_recover` and `simulator_erase` (#1286): the simulator tab's other device controls, over
/// `MCPServer` with a scripted context.
@Suite(.timeLimit(.minutes(1))) struct SimulatorDeviceControlToolsTests {
    static let booted = SimulatorToolsTests.booted
    static let off = SimulatorDevice(
        udid: "DDDD-4", name: "iPhone Duo", runtime: "iOS 27.0", state: .shutdown, isAvailable: true, ownedBySession: true)
    static let foreign = SimulatorToolsTests.off

    private static func context(_ devices: [SimulatorDevice] = [booted, off, foreign]) async -> FakeToolContext {
        let context = FakeToolContext()
        await context.setDevices(devices)
        return context
    }

    // MARK: rotate

    @Test func theRotateSchemaListsOrientationsAndDirections() async throws {
        let harness = MCPHarness(context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        let rotate = try #require(tools.first { $0["name"] == .string("simulator_rotate") })
        #expect(rotate["inputSchema"]?["properties"]?["orientation"]?["enum"]
            == .array([.string("portrait"), .string("landscapeRight"), .string("portraitUpsideDown"), .string("landscapeLeft")]))
        #expect(rotate["inputSchema"]?["properties"]?["direction"]?["enum"] == .array([.string("left"), .string("right")]))
        #expect(rotate["inputSchema"]?["required"] == nil)
        let erase = try #require(tools.first { $0["name"] == .string("simulator_erase") })
        #expect(erase["inputSchema"]?["required"] == .array([.string("udid")]))
        await harness.finish()
    }

    @Test func rotateByOrientationAndByDirectionReachTheContext() async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let landscape = await harness.callTool(id: 1, "simulator_rotate", arguments: #"{"orientation": "landscapeLeft"}"#)
        #expect(landscape.isError == false)
        #expect(landscape.text == "Rotated AAAA-1 to landscapeLeft (270° clockwise from portrait).")
        await context.setRotated(SimulatorRotated(orientation: .landscapeRight, displayDegrees: 90))
        let right = await harness.callTool(id: 2, "simulator_rotate", arguments: #"{"direction": "right", "udid": "AAAA-1"}"#)
        #expect(right.text == "Rotated AAAA-1 to landscapeRight (90° clockwise from portrait).")
        #expect(await context.deviceCalls == [.rotate("AAAA-1", nil, .landscapeLeft), .rotate("AAAA-1", .right, nil)])
        await harness.finish()
    }

    /// A foldable's lit screen can show its picture turned apart from the device: the answer says so.
    @Test func aFoldablesPictureTurnIsNamedWhenItDiffers() async {
        let context = await Self.context()
        await context.setRotated(SimulatorRotated(orientation: .landscapeRight, displayDegrees: 180))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_rotate", arguments: #"{"direction": "right"}"#)
        #expect(result.text == "Rotated AAAA-1 to landscapeRight (90° clockwise from portrait). Its lit screen shows the picture turned 180° clockwise.")
        await harness.finish()
    }

    @Test(arguments: [
        "{}", #"{"orientation": "portrait", "direction": "left"}"#, #"{"orientation": "sideways"}"#, #"{"orientation": "Portrait"}"#,
        #"{"direction": "up"}"#, #"{"direction": 1}"#, #"{"orientation": null}"#, #"{"direction": "left", "extra": 1}"#,
        #"{"direction": "left", "udid": "a b"}"#,
    ])
    func badRotateArgumentsAreToolErrorsAndNeverReachTheDaemon(arguments: String) async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_rotate", arguments: arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.simulatorCalls.isEmpty, "\(arguments)")
        await harness.finish()
    }

    @Test func rotateNeedsExactlyOneOfOrientationOrDirection() async {
        let harness = MCPHarness(context: await Self.context())
        let both = await harness.callTool(id: 1, "simulator_rotate", arguments: #"{"orientation": "portrait", "direction": "left"}"#)
        #expect(both.text == "pass exactly one of orientation or direction")
        await harness.finish()
    }

    @Test func aRotateRefusalIsTheToolsErrorText() async {
        let context = await Self.context()
        await context.failNextSimulatorCall(ProtocolError(code: .simulatorUnavailable, message: "rotation unavailable"))
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_rotate", arguments: #"{"direction": "left", "udid": "AAAA-1"}"#)
        #expect(result.isError == true && result.text == "rotation unavailable")
        await harness.finish()
    }

    // MARK: recover

    @Test func recoverReachesTheContext() async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_recover")
        #expect(result.isError == false && result.text == "Restarted the helper of AAAA-1.")
        #expect(await context.deviceCalls == [.recover("AAAA-1")])
        await harness.finish()
    }

    /// A fused worker's refusal on any tool names the tool that restarts it.
    /// `DaemonSession` hands a daemon refusal on as a `ToolError` carrying its code; both shapes get the hint.
    static let fuseMessage = "The simulator worker stopped after repeated crashes"
    static let fusedErrors: [any Error & Sendable] = [
        ToolError(fuseMessage, code: .workerFuse), ProtocolError(code: .workerFuse, message: fuseMessage),
    ]

    @Test(arguments: 0..<2)
    func aFusedWorkerErrorPointsAtRecover(shape: Int) async {
        let context = await Self.context()
        await context.failNextSimulatorCall(Self.fusedErrors[shape])
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_button", arguments: #"{"button": "home", "udid": "AAAA-1"}"#)
        #expect(result.isError == true)
        #expect(result.text == "The simulator worker stopped after repeated crashes. simulator_recover restarts it.")
        await harness.finish()
    }

    // MARK: erase

    @Test(arguments: [booted.udid, off.udid])
    func eraseReachesTheContextForAnOwnSimulator(udid: String) async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_erase", arguments: "{\"udid\": \"\(udid)\"}")
        #expect(result.isError == false)
        #expect(result.text == "Erased \(udid): it is shut down with no apps or data. simulator_open boots it again.")
        #expect(await context.deviceCalls == [.erase(udid)])
        await harness.finish()
    }

    @Test func eraseRefusesAnotherSessionsOrAnUnlistedSimulator() async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let foreign = await harness.callTool(id: 1, "simulator_erase", arguments: #"{"udid": "BBBB-2"}"#)
        #expect(foreign.isError == true && foreign.text?.contains("isn't this session's own simulator") == true)
        let unknown = await harness.callTool(id: 2, "simulator_erase", arguments: #"{"udid": "EEEE-5"}"#)
        #expect(unknown.isError == true && unknown.text?.contains("No simulator EEEE-5") == true)
        #expect(await context.deviceCalls.isEmpty)
        await harness.finish()
    }

    @Test(arguments: ["{}", #"{"udid": ""}"#, #"{"udid": "a b"}"#, #"{"udid": "AAAA-1", "extra": 1}"#, #"{"udid": null}"#])
    func eraseNeedsAValidUDIDAndSendsNothingWithout(arguments: String) async {
        let context = await Self.context()
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "simulator_erase", arguments: arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.simulatorCalls.isEmpty, "\(arguments)")
        await harness.finish()
    }
}
