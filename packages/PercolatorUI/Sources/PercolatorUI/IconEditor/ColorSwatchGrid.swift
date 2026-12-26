import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The icon editor's colours, for spaces and projects (#1583): the palette, any other colour, and for a project Default
/// (none). Ids: `color-<hex>`, `color-default`, `color-custom`.
public struct ColorSwatchGrid: View {
    private let current: String?
    private let palette: [String]
    private let offersDefault: Bool
    private let allowsCustom: Bool
    private let onPick: (String?) -> Void
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 28
    #else
    private let size: CGFloat = 22
    #endif

    /// `current` is `#RRGGBB`; nil, or anything else, is Default.
    public init(
        current: String?, palette: [String] = ProjectTint.presets.map(\.hex), offersDefault: Bool, allowsCustom: Bool,
        onPick: @escaping (String?) -> Void
    ) {
        self.current = current.flatMap(TintHex.normalized)
        self.palette = palette
        self.offersDefault = offersDefault
        self.allowsCustom = allowsCustom
        self.onPick = onPick
    }

    private var isCustom: Bool { current.map { !palette.contains($0) } ?? false }

    private var columns: [GridItem] {
        #if os(iOS)
        [GridItem(.adaptive(minimum: max(44, size + 12)))]
        #else
        Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 6)
        #endif
    }

    public var body: some View {
        LazyVGrid(columns: columns, spacing: Spacing.s) {
            if offersDefault { swatch(nil) }
            ForEach(palette, id: \.self) { swatch($0) }
            if allowsCustom { custom }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Color", bundle: #bundle))
    }

    private func swatch(_ hex: String?) -> some View {
        let isCurrent = hex == current
        let color = hex.map { ProjectTint.color(hex: $0) } ?? .gray
        let name = ProjectTint.name(of: hex)
        return Button { onPick(hex) } label: { circle(AnyShapeStyle(color), ring: isCurrent ? color : nil) }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityIdentifier(hex.map { "color-\($0)" } ?? "color-default")
    }

    /// The system's colour well under a swatch of ours: rainbow until a colour outside the palette is in use.
    private var custom: some View {
        let color = ProjectTint.color(hex: current)
        let rainbow = AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
        return ColorPicker(selection: Binding(
            get: { ProjectTint.pickerColor(hex: current) },
            set: { if let hex = ProjectTint.hex(from: $0) { onPick(hex) } }
        ), supportsOpacity: false) { Text("Custom color", bundle: #bundle) }
            .labelsHidden()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .frame(maxWidth: .infinity, minHeight: cellHeight)
            .overlay {
                circle(isCustom ? AnyShapeStyle(color) : AnyShapeStyle(rainbow), ring: isCustom ? color : nil).allowsHitTesting(false)
            }
            .help(Text("Custom color", bundle: #bundle))
            .accessibilityAddTraits(isCustom ? .isSelected : [])
            .accessibilityIdentifier("color-custom")
    }

    private var cellHeight: CGFloat {
        #if os(iOS)
        44
        #else
        size + 8
        #endif
    }

    private func circle(_ fill: AnyShapeStyle, ring: Color?) -> some View {
        Circle().fill(fill)
            .frame(width: size, height: size)
            .padding(4)
            .overlay { if let ring { Circle().strokeBorder(ring, lineWidth: 2) } }
            .frame(maxWidth: .infinity, minHeight: cellHeight)
            .contentShape(Rectangle())
    }
}

/// A project's colours, sent through `flow`. The mark moves when the daemon's answer arrives; a custom colour goes out once
/// the picker rests on it (a drag sends one change per step), and what is still waiting goes when the editor closes.
public struct ProjectColorGrid: View {
    private let current: String?
    private let flow: IconPickerFlow
    private let send: @MainActor (String?) async throws -> Void
    private let onOutcome: @MainActor (IconPickerFlow.Outcome) -> Void

    public init(
        settings: ProjectSettings?, flow: IconPickerFlow, send: @escaping @MainActor (String?) async throws -> Void,
        onOutcome: @escaping @MainActor (IconPickerFlow.Outcome) -> Void
    ) {
        current = ProjectTint.shown(settings)
        self.flow = flow
        self.send = send
        self.onOutcome = onOutcome
    }

    public var body: some View {
        ColorSwatchGrid(current: flow.customTint ?? current, offersDefault: true, allowsCustom: true) { hex in
            guard let hex, !ProjectTint.presets.contains(where: { $0.hex == hex }) else {
                flow.customTint = nil
                Task { onOutcome(await flow.run { try await send(hex) }) }
                return
            }
            flow.customTint = hex
        }
        .task(id: flow.customTint) {
            guard flow.customTint != nil else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            onOutcome(await flow.sendCustomTint(send))
        }
        .onDisappear { Task { onOutcome(await flow.sendCustomTint(send)) } }
    }
}
