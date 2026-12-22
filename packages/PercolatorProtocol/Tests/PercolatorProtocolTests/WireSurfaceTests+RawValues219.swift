@testable import PercolatorProtocol

/// Version 219's simulator/browser raw values, unchanged since (split for the file length limit).
extension WireSurfaceTests {
    static let simulatorRawValues219: [String: [String]] = [
        "SimulatorSetting": [
            "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
            "colorFilter", "liquidGlass", "locationSet", "locationClear",
        ],
        "SimulatorOrientation": ["portrait", "landscapeRight", "portraitUpsideDown", "landscapeLeft"],
        "SimulatorRotateDirection": ["left", "right"],
        "BootedSimulatorReason": ["live", "test", "agent", "held", "kept", "idle", "outside", "unknown"],
        "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
        "SimulatorTouch.Phase": ["down", "move", "up"],
        "SimulatorButton": ["home", "lock", "volumeUp", "volumeDown"],
        "SimulatorAppAction": ["launch", "terminate", "openURL"],
        "SimulatorFrameScreen": ["main", "cover", "inner"],
        "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        "BrowserMenuKind": ["context", "select"],
        "BrowserFileMode": ["open", "multiple", "folder", "save"],
        "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        "PanelRefreshMode": ["backoff", "always", "paused"],
    ]
}
