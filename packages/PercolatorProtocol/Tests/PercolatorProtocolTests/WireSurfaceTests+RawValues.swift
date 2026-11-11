import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins split from `WireSurfaceTests+MessageFields.swift` (file length limit): simulator/browser enum raw values.
extension WireSurfaceTests {
    /// Raw values of the simulator enums (#287); pinned from version 60. Renaming or dropping one breaks older peers.
    static let simulatorRawValueSurfaces: [Int: [String: [String]]] = [
        60: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        61: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        62: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        63: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        64: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        65: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        66: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
        ],
        67: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        ],
        68: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        ],
        69: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        ],
        70: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        ],
        71: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
        ],
        72: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
        ],
        73: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
        ],
        74: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        75: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        76: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        77: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        78: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        79: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        80: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        81: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        82: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        83: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        84: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
        85: [
            "SimulatorSetting": [
                "appearance", "contentSize", "increaseContrast", "reduceMotion", "reduceTransparency", "buttonShapes", "voiceOver",
                "colorFilter", "liquidGlass", "locationSet", "locationClear",
            ],
            "SimulatorBootState": ["Shutdown", "Booting", "Booted", "Shutting Down", "unknown"],
            "SimulatorTouch.Phase": ["down", "move", "up"],
            "SimulatorButton": ["home", "lock"],
            "SimulatorAppAction": ["launch", "terminate", "openURL"],
            "SimulatorFrameScreen": ["main", "cover", "inner"],
            "SimulatorWorkerStatus": ["running", "restarting", "fused", "stopped"],
            "BrowserMenuKind": ["context", "select"],
            "BrowserFileMode": ["open", "multiple", "folder", "save"],
            "BrowserMediaEndReason": ["detached", "unsubscribed", "tabGone", "hostUnavailable", "stalled", "stopped"],
        ],
    ]

    @Test func currentVersionMatchesItsPinnedSimulatorRawValues() {
        let current = [
            "SimulatorSetting": SimulatorSetting.allCases.map(\.rawValue),
            "SimulatorBootState": SimulatorBootState.allCases.map(\.rawValue),
            "SimulatorTouch.Phase": SimulatorTouch.Phase.allCases.map(\.rawValue),
            "SimulatorButton": SimulatorButton.allCases.map(\.rawValue),
            "SimulatorFrameScreen": SimulatorFrameScreen.allCases.map(\.rawValue),
            "SimulatorWorkerStatus": SimulatorWorkerStatus.allCases.map(\.rawValue),
            "SimulatorAppAction": SimulatorAppAction.allCases.map(\.rawValue),
            "BrowserMenuKind": BrowserMenuKind.allCases.map(\.rawValue),
            "BrowserFileMode": BrowserFileMode.allCases.map(\.rawValue),
            "BrowserMediaEndReason": BrowserMediaEndReason.allCases.map(\.rawValue),
        ]
        #expect(Self.simulatorRawValueSurfaces[ProtocolVersion.current] == current)
    }
}
