import SwiftUI
#if os(macOS)
import AppKit

/// The platform's bitmap image, for views that decode bytes themselves (`ProjectTile`).
typealias PlatformImage = NSImage

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}

extension Color {
    /// Behind editable text (`textBackgroundColor`; iOS `systemBackground`).
    static var platformTextBackground: Color { Color(nsColor: .textBackgroundColor) }
    /// A window's background (`windowBackgroundColor`; iOS `systemBackground`).
    static var platformWindowBackground: Color { Color(nsColor: .windowBackgroundColor) }
}
#else
import UIKit

/// The platform's bitmap image, for views that decode bytes themselves (`ProjectTile`).
typealias PlatformImage = UIImage

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}

extension Color {
    /// Behind editable text (`textBackgroundColor`; iOS `systemBackground`).
    static var platformTextBackground: Color { Color(uiColor: .systemBackground) }
    /// A window's background (`windowBackgroundColor`; iOS `systemBackground`).
    static var platformWindowBackground: Color { Color(uiColor: .systemBackground) }
}
#endif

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

    /// macOS `.checkbox`; iOS has none: `.switch`.
    @ViewBuilder func checkboxToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        toggleStyle(.switch)
        #endif
    }
}
