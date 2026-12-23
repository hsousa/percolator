@testable import PercolatorProtocol

/// Version 223's message fields and simulator raw values (#1544).
extension WireSurfaceTests {
    static let messageFieldSurfaces223: [String: [String]] = messageFieldSurfaces222.merging([
        "SimulatorPointerParams": ["events", "sessionID", "udid"],
        "SimulatorPointerEvent": ["buttons", "dx", "dy", "kind", "phase", "x", "y"],
    ]) { $1 }

    static let simulatorRawValues223: [String: [String]] = simulatorRawValues219.merging([
        "SimulatorPointerEvent.Kind": ["begin", "move", "buttons", "scroll", "end"],
        "SimulatorPointerEvent.ScrollPhase": ["began", "changed", "ended"],
    ]) { $1 }
}
