import Foundation
import Testing
@testable import PercolatorProtocol

/// 74 (#351): `SimulatorDeviceState.frames` and `simulator.frameImage`.
@Suite(.timeLimit(.minutes(1))) struct SimulatorFrameWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    static let frame = SimulatorFrame(
        id: "abc123", screen: .main, imageWidth: 430, imageHeight: 900,
        screenRect: SimulatorFrameRect(x: 20, y: 20, width: 390, height: 860), screenCornerRadius: 55)

    @Test func theFramesShipFromVersion74() {
        #expect(ProtocolVersion.current >= 75)
    }

    @Test func aFrameAndAStateWithFramesRoundTrip() throws {
        #expect(try roundTrip(Self.frame) == Self.frame)
        let state = SimulatorDeviceState(udid: "U", status: .running, frames: [Self.frame], litScreen: .cover)
        #expect(try roundTrip(state) == state)
        let raw = String(decoding: try PercolatorJSON.encoder().encode(state), as: UTF8.self)
        #expect(raw.contains(#""litScreen":"cover""#))
        #expect(!raw.contains("buttons"))
    }

    /// `litScreen` is tolerant: missing, unknown or malformed decodes as nil, the rest of the state kept.
    @Test func litScreenDecodesTolerantly() throws {
        #expect(try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running"}"#).litScreen == nil)
        #expect(try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","litScreen":"inner"}"#).litScreen == .inner)
        for bad in [#""side""#, "5", "null"] {
            let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","hinge":10,"litScreen":\#(bad)}"#)
            #expect(state.litScreen == nil)
            #expect(state.hinge == 10)
        }
    }

    /// An older 74 build's frame with `buttons` still decodes (the key is ignored).
    @Test func aFrameWithAnExtraButtonsKeyDecodes() throws {
        let rect = #"{"x":0,"y":0,"width":1,"height":1}"#
        let raw = #"{"id":"a","screen":"main","imageWidth":1,"imageHeight":1,"screenRect":\#(rect),"screenCornerRadius":0,"buttons":[]}"#
        #expect(try decode(SimulatorFrame.self, raw).id == "a")
    }

    @Test func aStateWithoutFramesDecodesAsNil() throws {
        let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running"}"#)
        #expect(state.frames == nil)
        let bad = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","frames":"x"}"#)
        #expect(bad.frames == nil)
    }

    /// A hostile or partial `frames` never fails the state: one bad frame (unknown screen, missing field) drops the whole
    /// list to nil, the rest of the state kept; an empty list stays empty.
    @Test func hostileOrPartialFramesDecodeAsNil() throws {
        let rect = #"{"x":0,"y":0,"width":1,"height":1}"#
        let good = #"{"id":"a","screen":"main","imageWidth":1,"imageHeight":1,"screenRect":\#(rect),"screenCornerRadius":0}"#
        let unknownScreen = good.replacingOccurrences(of: #""screen":"main""#, with: #""screen":"side""#)
        let missingField = good.replacingOccurrences(of: #","screenCornerRadius":0"#, with: "")
        for bad in [unknownScreen, missingField, #"{"id":5}"#, "null"] {
            let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","hinge":10,"frames":[\#(good),\#(bad)]}"#)
            #expect(state.frames == nil)
            #expect(state.hinge == 10 && state.udid == "U")
        }
        #expect(try decode(SimulatorFrame.self, good).screen == .main)
        let empty = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","frames":[]}"#)
        #expect(empty.frames == [])
    }

    /// 184: corners that differ round-trip; an older daemon's frame has none; malformed reads nil, the frame kept.
    @Test func cornerRadiiRoundTripAndDecodeTolerantly() throws {
        var uneven = Self.frame
        uneven.screenCornerRadii = SimulatorCornerRadii(topLeft: 8, topRight: 59, bottomLeft: 8, bottomRight: 59)
        #expect(try roundTrip(uneven) == uneven)
        let rect = #"{"x":0,"y":0,"width":1,"height":1}"#
        for extra in ["", #","screenCornerRadii":5"#, #","screenCornerRadii":{"topLeft":1}"#] {
            let raw = #"{"id":"a","screen":"main","imageWidth":1,"imageHeight":1,"screenRect":\#(rect),"screenCornerRadius":3\#(extra)}"#
            let frame = try decode(SimulatorFrame.self, raw)
            #expect(frame.screenCornerRadii == nil && frame.screenCornerRadius == 3)
        }
    }

    /// 192 (#1371): a frame's pressable buttons, golden JSON.
    @Test func buttonsEncodeAsGoldenJSONAndRoundTrip() throws {
        let button = SimulatorFrameButton(button: .volumeDown, rect: SimulatorFrameRect(x: 1, y: 2, width: 3, height: 4))
        let raw = String(decoding: try PercolatorJSON.encoder().encode(button), as: UTF8.self)
        #expect(raw == #"{"button":"volumeDown","rect":{"height":4,"width":3,"x":1,"y":2}}"#)
        var framed = Self.frame
        framed.buttons = [button, SimulatorFrameButton(button: .lock, rect: SimulatorFrameRect(x: 425, y: 200, width: 5, height: 80))]
        #expect(try roundTrip(framed) == framed)
    }

    /// `buttons` is lossy: an entry with an unknown button (a newer daemon's) or a bad rect is dropped, the rest kept; a
    /// non-list reads nil; an older daemon's frame has none. The frame itself always decodes.
    @Test func buttonsDecodeLossily() throws {
        let rect = #"{"x":0,"y":0,"width":1,"height":1}"#
        let base = #"{"id":"a","screen":"main","imageWidth":1,"imageHeight":1,"screenRect":\#(rect),"screenCornerRadius":0"#
        #expect(try decode(SimulatorFrame.self, base + "}").buttons == nil)
        let good = #"{"button":"home","rect":\#(rect)}"#
        let entries = [good, #"{"button":"action","rect":\#(rect)}"#, #"{"button":"lock","rect":{"x":"no"}}"#,
                       #"{"button":"lock"}"#, "5", "null", #"{"button":"volumeUp","rect":\#(rect)}"#]
        let frame = try decode(SimulatorFrame.self, base + #","buttons":[\#(entries.joined(separator: ","))]}"#)
        #expect(frame.buttons?.map(\.button) == [.home, .volumeUp])
        for bad in ["5", #""x""#, "{}"] {
            #expect(try decode(SimulatorFrame.self, base + #","buttons":\#(bad)}"#).buttons == nil)
        }
    }

    /// Non-finite or negative-size rects never reach a client as a hit area.
    @Test func buttonsWithNonsenseRectsAreDropped() throws {
        let rect = #"{"x":0,"y":0,"width":1,"height":1}"#
        let base = #"{"id":"a","screen":"main","imageWidth":1,"imageHeight":1,"screenRect":\#(rect),"screenCornerRadius":0"#
        let zero = #"{"button":"home","rect":{"x":0,"y":0,"width":0,"height":1}}"#
        let negative = #"{"button":"home","rect":{"x":0,"y":0,"width":-4,"height":1}}"#
        let frame = try decode(SimulatorFrame.self, base + #","buttons":[\#(zero),\#(negative)]}"#)
        #expect(frame.buttons == [])
    }

    @Test func buttonRawValues() {
        #expect(SimulatorButton.allCases.map(\.rawValue) == ["home", "lock", "volumeUp", "volumeDown"])
    }

    @Test func screenRawValues() {
        #expect(SimulatorFrameScreen.allCases.map(\.rawValue) == ["main", "cover", "inner"])
    }

    @Test func theFrameImageRequestRoundTripsAndKeepsItsMethodString() throws {
        let request = Request.simulatorFrameImage(SimulatorFrameImageParams(sessionID: Self.session, udid: "U", frameID: "abc"))
        #expect(request.method == "simulator.frameImage")
        #expect(try roundTrip(Envelope.request(id: 3, request)) == .request(id: 3, request))
    }

    @Test func theFrameImageResponseRoundTrips() throws {
        let response = Response.simulatorFrameImage(SimulatorFrameImage(png: Data([1, 2, 3, 255])))
        #expect(try roundTrip(Envelope.response(id: 3, response)) == .response(id: 3, response))
        let raw = try PercolatorJSON.encoder().encode(Envelope.response(id: 3, response))
        #expect(String(decoding: raw, as: UTF8.self).contains("\"simulatorFrameImage\""))
    }
}
