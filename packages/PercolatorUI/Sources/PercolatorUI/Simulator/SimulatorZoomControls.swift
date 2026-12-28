#if os(macOS)
import AppKit
#endif
import Foundation
import SwiftUI

/// Which zoom buttons are enabled (#292, pure): none without a picture; Zoom In below the top; Zoom Out while zoomed
/// past fit; Fit unless at fit; Actual Size always (with a picture). `isFit` highlights Fit.
struct SimulatorZoomButtons: Equatable {
    var zoomIn: Bool
    var zoomOut: Bool
    var fit: Bool
    var actualSize: Bool
    var isFit: Bool

    static func make(zoom: SimulatorZoom, enabled: Bool) -> Self {
        guard enabled else { return Self(zoomIn: false, zoomOut: false, fit: false, actualSize: false, isFit: zoom.isFit) }
        return Self(zoomIn: zoom.scale < SimulatorZoom.maxScale, zoomOut: zoom.pans, fit: !zoom.isFit, actualSize: true,
                    isFit: zoom.isFit)
    }
}

extension SimulatorToolbarLayout {
    /// The toolbar width from which the four zoom buttons sit in the bar; narrower, one Zoom menu.
    static let inlineZoomMinWidth: Double = 540

    static func showsInlineZoom(width: Double) -> Bool { width.isFinite && width >= inlineZoomMinWidth }

    /// The toolbar width from which the zoom menu fits beside one more button: the speaker's (#1612) or notes mode's (#1648).
    /// Narrower, it gives way for as long as the speaker or a notes button in use shows: zoom keeps its shortcuts and the
    /// pinch.
    static let zoomBesideButtonMinWidth: Double = 268
    static let buttonWidth: Double = 32

    static func showsZoom(width: Double, besideSound: Bool, besideNotes: Bool = false) -> Bool {
        let buttons = (besideSound ? 1 : 0) + (besideNotes ? 1 : 0)
        return buttons == 0 || (width.isFinite && width >= zoomBesideButtonMinWidth + Double(buttons - 1) * buttonWidth)
    }

    /// Notes mode's button gives way to the zoom menu (the Session menu and the palette have it too), unless the mode is on or
    /// notes wait to be sent (`inUse`).
    static func showsNotes(width: Double, besideSound: Bool, inUse: Bool) -> Bool {
        inUse || showsZoom(width: width, besideSound: besideSound, besideNotes: true)
    }
}

/// A zoom keyboard shortcut while the picture has keyboard focus (#292): ⌘= / ⌘+ in, ⌘- out, ⌘0 fit. Only these with
/// Command (Shift allowed for +): ⌘1...9 stay the app's session switch.
enum SimulatorZoomKey: Equatable {
    case zoomIn, zoomOut, fit

    #if os(macOS)
    init?(characters: String?, modifiers: NSEvent.ModifierFlags) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command || flags == [.command, .shift], let characters else { return nil }
        switch characters {
        case "=", "+": self = .zoomIn
        case "-" where flags == .command: self = .zoomOut
        case "0" where flags == .command: self = .fit
        default: return nil
        }
    }
    #endif
}

/// The zoom actions the toolbar offers (the surface owns the zoom state).
struct SimulatorZoomActions {
    var buttons = SimulatorZoomButtons.make(zoom: .fit, enabled: false)
    var zoomIn: @MainActor () -> Void = {}
    var zoomOut: @MainActor () -> Void = {}
    var fit: @MainActor () -> Void = {}
    var actualSize: @MainActor () -> Void = {}

    static let none = SimulatorZoomActions()
}

/// Zoom Out, Fit, Actual Size, Zoom In (Device Hub's order; #292). `inline`: four icon buttons (ids
/// `simulator-zoom-out|fit|actual|in`, Fit highlighted while fitted); otherwise one menu button `simulator-zoom-menu`.
struct SimulatorZoomGroup: View {
    let zoom: SimulatorZoomActions
    let inline: Bool

    var body: some View {
        if inline {
            HStack(spacing: Spacing.xs) {
                SimulatorIconButton(systemImage: "minus.magnifyingglass", title: Self.zoomOutTitle, id: "simulator-zoom-out",
                                    enabled: zoom.buttons.zoomOut, help: Text("Zoom Out (⌘-)", bundle: #bundle), action: zoom.zoomOut)
                SimulatorIconButton(systemImage: "arrow.up.left.and.down.right.magnifyingglass", title: Self.fitTitle,
                                    id: "simulator-zoom-fit", enabled: zoom.buttons.fit,
                                    help: Text("Zoom to Fit (⌘0)", bundle: #bundle), action: zoom.fit)
                    .background(Capsule().fill(Color.accentColor.opacity(zoom.buttons.isFit ? 0.2 : 0)))
                    .accessibilityAddTraits(zoom.buttons.isFit ? .isSelected : [])
                SimulatorIconButton(systemImage: "1.magnifyingglass", title: Self.actualTitle, id: "simulator-zoom-actual",
                                    enabled: zoom.buttons.actualSize, action: zoom.actualSize)
                SimulatorIconButton(systemImage: "plus.magnifyingglass", title: Self.zoomInTitle, id: "simulator-zoom-in",
                                    enabled: zoom.buttons.zoomIn, help: Text("Zoom In (⌘+)", bundle: #bundle), action: zoom.zoomIn)
            }
        } else {
            Menu {
                Button(action: zoom.zoomIn) { Self.zoomInTitle }.disabled(!zoom.buttons.zoomIn)
                Button(action: zoom.zoomOut) { Self.zoomOutTitle }.disabled(!zoom.buttons.zoomOut)
                Button(action: zoom.fit) { Self.fitTitle }.disabled(!zoom.buttons.fit)
                Button(action: zoom.actualSize) { Self.actualTitle }.disabled(!zoom.buttons.actualSize)
            } label: {
                Image(systemName: "plus.magnifyingglass").font(BarSymbol.font).frame(width: 24, height: 28)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!zoom.buttons.actualSize)
            .help(Text("Zoom", bundle: #bundle))
            .accessibilityLabel(Text("Zoom", bundle: #bundle))
            .accessibilityIdentifier("simulator-zoom-menu")
        }
    }

    static var zoomInTitle: Text { Text("Zoom In", bundle: #bundle) }
    static var zoomOutTitle: Text { Text("Zoom Out", bundle: #bundle) }
    static var fitTitle: Text { Text("Zoom to Fit", bundle: #bundle) }
    static var actualTitle: Text { Text("Actual Size", bundle: #bundle) }
}

/// What the toolbar's zoom actions need from the picture area's last layout (#292): the body at fit, the area, the
/// Actual Size scale.
struct SimulatorZoomFrame: Equatable {
    var content: CGRect = .zero
    var area: CGSize = .zero
    var actualSize: CGFloat?
}

/// Shown while zoomed in (Device Hub's "Zoom Controls" hint): how to move around; dismissible
/// (`simulator-zoom-hint`, close `simulator-zoom-hint-close`).
struct SimulatorZoomHint: View {
    let onClose: @MainActor () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text("Zoom Controls", bundle: #bundle).font(.caption.weight(.semibold))
                Text("Hold ⌘ and drag, or scroll, to move around.", bundle: #bundle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 18, height: 18).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(Text("Hide", bundle: #bundle))
            .accessibilityLabel(Text("Hide", bundle: #bundle))
            .accessibilityIdentifier("simulator-zoom-hint-close")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .glassEffect(in: .rect(cornerRadius: 16))
        // Never wider than the pane (a fixed-size hint widened the whole surface and pushed the bars out).
        .padding(.horizontal, Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-zoom-hint")
    }
}
