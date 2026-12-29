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

    /// Puts `text` on the general pasteboard.
    static func copyText(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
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

/// The `arrowEdge` that opens a popover on a given side of its anchor (#1212). macOS `arrowEdge` is the anchor's edge
/// the popover attaches to (`.top` = above); iOS it is the popover's edge the arrow sits on (`.top` = below).
enum PopoverSide {
    static func arrowEdge(opening side: Edge) -> Edge {
        #if os(macOS)
        side
        #else
        switch side {
        case .top: .bottom
        case .bottom: .top
        case .leading: .trailing
        case .trailing: .leading
        }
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

    /// A popover that opens on `side` of its anchor (`.top` = above it). Shared views never pass a raw `arrowEdge`:
    /// its meaning flips between platforms (`PopoverSide.arrowEdge`), so one edge opens a bar's popover off-screen or
    /// squeezed on the other. iOS keeps it a popover at compact width, never a sheet.
    @ViewBuilder func popover(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                              opening side: Edge, @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(macOS)
        popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: PopoverSide.arrowEdge(opening: side),
                content: content)
        #else
        popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: PopoverSide.arrowEdge(opening: side)) {
            content().presentationCompactAdaptation(.popover)
        }
        #endif
    }

    /// A pointing hand over a clickable area that is no standard control: macOS `.pointerStyle(.link)`; iPadOS
    /// `.hoverEffect(.highlight)` (the pointer morphs onto it).
    @ViewBuilder func clickablePointer() -> some View {
        #if os(macOS)
        pointerStyle(.link)
        #else
        hoverEffect(.highlight)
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

/// What an always-visible scroll bar (macOS without a trackpad, or by the person's setting) takes of its scroll view; 0 for
/// overlay ones.
@MainActor enum ScrollBarRoom {
    static var width: CGFloat {
        #if os(macOS)
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        #else
        0
        #endif
    }
}
