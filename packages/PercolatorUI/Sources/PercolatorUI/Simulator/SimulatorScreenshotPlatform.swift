import Foundation

/// Save…'s chooser for one click: writes the PNG where the person picks and answers the file, nil when cancelled or
/// when the platform keeps no file of ours (the iOS share sheet).
public typealias SimulatorScreenshotSaver = @MainActor (_ png: Data, _ now: Date) async throws -> URL?

/// What a simulator tab's screenshots do on this platform (#294): the Mac app's pasteboard/Desktop/save panel/Finder,
/// the iOS app's pasteboard and share sheet. The flow (`SimulatorTabController`) is shared.
@MainActor
public protocol SimulatorScreenshotPlatform {
    /// Puts the PNG on the clipboard.
    func copy(_ png: Data)
    /// Option-click (Mac): straight to a file; answers it.
    func saveDirectly(_ png: Data, now: Date) throws -> URL
    /// Called at the click, before any suspension (the Mac takes the clicked window then).
    func saver() -> SimulatorScreenshotSaver
    /// Shows a saved file (Finder); only offered where `SimulatorScreenshotFlow.canReveal` says so.
    func reveal(_ url: URL)
}
