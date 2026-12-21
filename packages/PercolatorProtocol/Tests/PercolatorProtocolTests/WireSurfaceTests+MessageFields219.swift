@testable import PercolatorProtocol

/// Version 219's message fields (#1521).
extension WireSurfaceTests {
    static let messageFieldSurfaces219: [String: [String]] = messageFieldSurfaces218.merging([
        "BrowserMediaAttachParams": ["codecs", "maxFps", "maxPixels", "stills", "surface", "tabID"],
    ]) { $1 }
}
