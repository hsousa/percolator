import SwiftUI
#if os(macOS)
import AppKit

/// The platform's bitmap image, for views that decode bytes themselves (`ProjectTile`).
typealias PlatformImage = NSImage
/// The platform's colour and font (`TranscriptPalette` hosts, #983).
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}

extension PlatformImage {
    /// The image `data` decodes to; nil when it doesn't (or decodes to an unusable image).
    static func decoded(_ data: Data) -> PlatformImage? { NSImage(data: data).flatMap { $0.isValid ? $0 : nil } }
}

extension Color {
    /// Behind editable text (`textBackgroundColor`; iOS `systemBackground`).
    static var platformTextBackground: Color { Color(nsColor: .textBackgroundColor) }
    /// A window's background (`windowBackgroundColor`; iOS `systemBackground`).
    static var platformWindowBackground: Color { Color(nsColor: .windowBackgroundColor) }
    /// The tertiary label colour (`tertiaryLabelColor`; iOS `tertiaryLabel`).
    static var platformTertiaryLabel: Color { Color(nsColor: .tertiaryLabelColor) }

    /// sRGB `light` in the light appearance, `dark` in the dark one (components 0...1; `ProjectTint`, `SyntaxPalette`).
    static func appearance(light: UnitRGB, dark: UnitRGB) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
}
#else
import UIKit

/// The platform's bitmap image, for views that decode bytes themselves (`ProjectTile`).
typealias PlatformImage = UIImage
/// The platform's colour and font (`TranscriptPalette` hosts, #983).
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}

extension PlatformImage {
    /// The image `data` decodes to; nil when it doesn't.
    static func decoded(_ data: Data) -> PlatformImage? { UIImage(data: data) }
}

extension Color {
    /// Behind editable text (`textBackgroundColor`; iOS `systemBackground`).
    static var platformTextBackground: Color { Color(uiColor: .systemBackground) }
    /// A window's background (`windowBackgroundColor`; iOS `systemBackground`).
    static var platformWindowBackground: Color { Color(uiColor: .systemBackground) }
    /// The tertiary label colour (`tertiaryLabelColor`; iOS `tertiaryLabel`).
    static var platformTertiaryLabel: Color { Color(uiColor: .tertiaryLabel) }

    /// sRGB `light` in the light appearance, `dark` in the dark one (components 0...1; `ProjectTint`, `SyntaxPalette`).
    static func appearance(light: UnitRGB, dark: UnitRGB) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
}
#endif

/// sRGB components, 0...1.
typealias UnitRGB = (red: Double, green: Double, blue: Double)

/// Pasteboard and window facts a shared view needs.
@MainActor enum PlatformServices {
    /// Puts the image `data` decodes to on the general pasteboard; false when it doesn't decode.
    @discardableResult
    static func copyImage(_ data: Data) -> Bool {
        #if os(macOS)
        guard let image = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([image])
        #else
        guard let image = UIImage(data: data) else { return false }
        UIPasteboard.general.image = image
        return true
        #endif
    }

    /// The key window's size (a sheet is fitted to it); nil when there is none to ask.
    static var keyWindowSize: CGSize? {
        #if os(macOS)
        // `NSApp` is nil outside an app (package tests).
        (NSApp?.keyWindow ?? NSApp?.mainWindow)?.frame.size
        #else
        nil
        #endif
    }

    /// Whether Option is held now (a ⌥-click); never on iOS.
    static var optionKeyDown: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    /// Whether the key window (where a key event lands) is in macOS full screen; never on iOS.
    static var keyWindowIsFullScreen: Bool {
        #if os(macOS)
        NSApp?.keyWindow?.styleMask.contains(.fullScreen) ?? false
        #else
        false
        #endif
    }

    /// Takes the key window out of full screen (no-op when it isn't, and on iOS).
    static func exitKeyWindowFullScreen() {
        #if os(macOS)
        guard let window = NSApp?.keyWindow, window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
        #endif
    }
}

/// Styles one platform lacks, mapped to the nearest the other has, so a shared view builds for both.
extension View {
    /// macOS `.link` (accent text, pointing hand); iOS has no link button style: `.borderless` (accent text).
    @ViewBuilder func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// A popover that opens above its anchor (a control at the bottom of the window, like the composer's). The edges
    /// mean opposite things: macOS `arrowEdge` is the anchor's edge the popover attaches to, iOS the popover's edge
    /// the arrow sits on (`.top` there opens it below the anchor, squeezed against the screen's bottom). iOS keeps it a
    /// popover at compact width, never a sheet.
    @ViewBuilder func popoverAbove(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(macOS)
        popover(isPresented: isPresented, arrowEdge: .top, content: content)
        #else
        popover(isPresented: isPresented, arrowEdge: .bottom) { content().presentationCompactAdaptation(.popover) }
        #endif
    }

    /// macOS `.checkbox`; iOS has none: `.switch`.
    @ViewBuilder func checkboxToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        toggleStyle(.switch)
        #endif
    }
}
