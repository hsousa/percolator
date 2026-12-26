import Foundation
import Testing
@testable import PercolatorProtocol

/// 243 (#1612): `simulator.setSound`, `SimulatorDeviceState.sound` and the `simulators.muteDuringTests` setting.
@Suite(.timeLimit(.minutes(1))) struct SimulatorSoundWireTests {
    private func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(json.utf8)) }

    @Test func requestGolden() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let envelope = Envelope.request(id: 7, .simulatorSetSound(SimulatorSoundParams(sessionID: session, udid: "U-1", on: true)))
        let golden = #"{"id":7,"method":"simulator.setSound","params":{"on":true,"sessionID":"h:s","udid":"U-1"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
        #expect(!ProtocolFeature.isSupported(method: "simulator.setSound", byPeer: 239))
        #expect(ProtocolFeature.isSupported(method: "simulator.setSound", byPeer: 243))
    }

    @Test func aDevicesSoundIsOptionalAndTolerant() throws {
        let muted = SimulatorDeviceState(udid: "U", status: .running, sound: .muted)
        #expect(try decode(SimulatorDeviceState.self, json(muted)) == muted)
        #expect(try !json(SimulatorDeviceState(udid: "U", status: .running)).contains("sound"))
        #expect(try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","sound":"on"}"#).sound == .on)
        for bad in ["\"loud\"", "1", "null"] {
            let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","hinge":10,"sound":\#(bad)}"#)
            #expect(state.sound == nil && state.hinge == 10)
        }
    }

    @Test func theSettingIsAGitOnlyProjectKeyAndAHostKey() throws {
        let key = ProjectSettingKey.muteSimulatorsDuringTests
        #expect(key.rawValue == "simulators.muteDuringTests" && HostSettingKey.simulatorsMuteDuringTests == key.rawValue)
        #expect(key.isGitOnly && !key.isCommand && !key.isLandingKey)
        var user = ProjectUserSettings()
        user[key] = .bool(false)
        #expect(user.isEmpty && user[key] == nil)
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, simulatorsMuteDuringTests: false)
        #expect(try decode(HostSettings.self, json(settings)) == settings)
        #expect(try decode(HostSettings.self, #"{"xcslotShims":true}"#).simulatorsMuteDuringTests == nil)
        #expect(try decode(HostSettings.self, #"{"xcslotShims":true,"simulatorsMuteDuringTests":"x"}"#).simulatorsMuteDuringTests == nil)
    }
}
