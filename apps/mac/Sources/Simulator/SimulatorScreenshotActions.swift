import AppKit
import Foundation
import PercolatorUI
import UniformTypeIdentifiers

/// Where a simulator screenshot ends on this Mac (#290): the pasteboard, the Desktop, a save panel, Finder. The
/// pasteboard and the Desktop are seams for tests.
@MainActor
struct SimulatorScreenshotActions: SimulatorScreenshotPlatform {
    var pasteboard: NSPasteboard = .general
    var desktop: () -> URL = { FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0] }
    /// What a saved screenshot is marked with (#536), asked at each save: the host's `FileQuarantine.for`. A file that
    /// can't be marked is removed and the save throws.
    var quarantine: @MainActor () -> FileQuarantine = { .none }

    /// Collisions tried after the plain name before giving up (" 2" … " 999").
    static let maxSuffix = 999

    /// Replaces the pasteboard's contents with the PNG.
    func copy(_ png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    /// Writes to the Desktop under `SimulatorScreenshotFlow.fileName(at: now)`, then " 2", " 3"… on a collision: never
    /// overwrites a file.
    func saveDirectly(_ png: Data, now: Date) throws -> URL {
        let folder = desktop()
        let name = SimulatorScreenshotFlow.fileName(at: now)
        for index in 1...Self.maxSuffix {
            let url = folder.appending(path: Self.candidate(name, index: index), directoryHint: .notDirectory)
            do {
                try png.write(to: url, options: .withoutOverwriting)
                try quarantine().apply(to: url)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Runs the configured panel and returns the chosen file (nil = cancelled). Test seam.
    var choose: @MainActor (NSSavePanel, NSWindow?) async -> URL? = Self.present

    /// A sheet on `window` (#392: a free-standing panel can open behind the window or on another Space, so Save…
    /// looked like it did nothing); free-standing only without one.
    static func present(_ panel: NSSavePanel, on window: NSWindow?) async -> URL? {
        let response = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return response == .OK ? panel.url : nil
    }

    /// The save panel (PNG, the default name) on `window`; nil when cancelled. A failed write throws.
    func saveWithPanel(_ png: Data, now: Date, window: NSWindow?) async throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = SimulatorScreenshotFlow.fileName(at: now)
        panel.canCreateDirectories = true
        guard let url = await choose(panel, window) else { return nil }
        try png.write(to: url, options: .atomic)
        try quarantine().apply(to: url)
        return url
    }

    /// Save… prepared at the click: the panel goes on the window the click came from (the key window without a current
    /// event).
    func saver() -> SimulatorScreenshotSaver {
        saver(window: NSApp.currentEvent?.window ?? NSApp.keyWindow)
    }

    /// Save… on `window` (tests pass it).
    func saver(window: NSWindow?) -> SimulatorScreenshotSaver {
        { png, now in try await saveWithPanel(png, now: now, window: window) }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// `name` for the first try, then "<stem> <index>.<ext>".
    static func candidate(_ name: String, index: Int) -> String {
        guard index > 1 else { return name }
        let url = URL(filePath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        return ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
    }
}

extension SimulatorScreenshotActions {
    /// `host`'s screenshots: a remote host's are quarantined (#536).
    init(host: HostScope) {
        self.init()
        quarantine = { [connection = host.connection] in FileQuarantine.for(connection) }
    }
}
