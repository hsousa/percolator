import PercolatorProtocol
import SwiftUI

/// The device frame's hardware buttons as click targets (#1371), shared by both apps. Laid over the picture area at the
/// buttons' drawn rects (`SimulatorHitMap.buttons`), outside the turned/scaled device group like the touch layer; the
/// frame PNG draws the buttons themselves, so this only adds hover (pointer + highlight), the pressed dim, help and
/// accessibility. A click is one tap of the device's button (`simulator.button`).
struct SimulatorFrameButtons: View {
    let buttons: [SimulatorFrameLayout.Button]
    let isEnabled: Bool
    let press: @MainActor (SimulatorButton) -> Void

    var body: some View {
        ForEach(buttons, id: \.button) { item in
            Button { press(item.button) } label: { Color.clear }
                .buttonStyle(SimulatorFrameButtonStyle(cornerRadius: min(item.rect.width, item.rect.height) / 2))
                .frame(width: item.rect.width, height: item.rect.height)
                .modifier(ClickablePointer(isEnabled: isEnabled))
                .help(item.button.title)
                .accessibilityLabel(item.button.title)
                .accessibilityIdentifier("simulator-frame-button-\(item.button.rawValue)")
                .position(x: item.rect.midX, y: item.rect.midY)
                .disabled(!isEnabled)
        }
    }
}

/// The pointing hand only over a button that can be pressed.
private struct ClickablePointer: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled { content.clickablePointer() } else { content }
    }
}

/// Hover lightens the drawn button, a press darkens it; nothing while disabled.
private struct SimulatorFrameButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct Face: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(fill)
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            switch SimulatorFrameButtonTone(enabled: isEnabled, pressed: configuration.isPressed, hovering: hovering) {
            case .none: .clear
            case .hover: .white.opacity(0.25)
            case .pressed: .black.opacity(0.35)
            }
        }
    }
}

/// How a frame button is tinted over its drawn art: pressed wins over hover; a disabled one is never tinted.
enum SimulatorFrameButtonTone: Equatable {
    case none, hover, pressed

    init(enabled: Bool, pressed: Bool, hovering: Bool) {
        self = !enabled ? .none : pressed ? .pressed : hovering ? .hover : .none
    }
}

extension SimulatorButton {
    /// The button's name for help and accessibility.
    var title: String {
        switch self {
        case .home: String(localized: "Home", bundle: #bundle)
        case .lock: String(localized: "Lock", bundle: #bundle)
        case .volumeUp: String(localized: "Volume Up", bundle: #bundle)
        case .volumeDown: String(localized: "Volume Down", bundle: #bundle)
        }
    }
}
