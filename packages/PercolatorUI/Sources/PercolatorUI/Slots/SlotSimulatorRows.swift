import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a queue list needs to draw and act on a host's booted simulators. A nil action hides it everywhere.
public struct SlotSimulatorSection {
    /// In `SlotSimulatorList.ordered` order.
    public let simulators: [BootedSimulator]
    public let cap: Int?
    private let total: UInt64?
    /// False: the list draws only the meter (iOS lists the rows in a section of its own).
    public var showsRows = true
    let owner: @MainActor (BootedSimulator) -> SlotSimulatorOwner?
    public let support: SlotSimulatorSupport
    let onShowSession: (@MainActor (BootedSimulator) -> Void)?
    let onShutDown: (@MainActor (BootedSimulator) -> Void)?
    let onKeep: (@MainActor (BootedSimulator) -> Void)?

    /// Nil while the daemon tracks no simulators or none is booted. `onShowSession` is offered only for a simulator with
    /// a known `owner`.
    public init?(
        snapshot: SlotSnapshot, total: UInt64? = nil, owner: @escaping @MainActor (BootedSimulator) -> SlotSimulatorOwner?,
        support: SlotSimulatorSupport = SlotSimulatorSupport(), onShowSession: (@MainActor (BootedSimulator) -> Void)? = nil,
        onShutDown: (@MainActor (BootedSimulator) -> Void)? = nil, onKeep: (@MainActor (BootedSimulator) -> Void)? = nil
    ) {
        guard let booted = snapshot.simulators, !booted.isEmpty else { return nil }
        simulators = SlotSimulatorList.ordered(booted)
        cap = snapshot.simulatorCap
        self.total = total
        self.owner = owner
        self.support = support
        self.onShowSession = onShowSession
        self.onShutDown = onShutDown
        self.onKeep = onKeep
    }

    public var meter: SlotSimulatorMeter { SlotSimulatorMeter(simulators: simulators, cap: cap, total: total) }

    /// The session's name, for the shut down question.
    @MainActor public func sessionName(of simulator: BootedSimulator) -> String? { owner(simulator)?.session }
}

/// One booted simulator (`build-queue-sim-<udid>`): tile, name over its owner, the reason chip and its memory. On the Mac
/// hovering or focusing shows ✕ (`build-queue-sim-shutdown-<udid>`) in place of the memory. iOS: the memory sits in the
/// subtitle and the row's swipe actions are the host's. The context menu is the same on both. Its own `TimelineView`
/// ticks the chip.
public struct SlotSimulatorRow: View {
    static let tileSize: CGFloat = 16

    private let simulator: BootedSimulator
    private let section: SlotSimulatorSection
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ simulator: BootedSimulator, in section: SlotSimulatorSection) {
        self.simulator = simulator
        self.section = section
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            row(SlotSimulatorPresentation(simulator, owner: section.owner(simulator), now: context.date))
        }
    }

    private var shutDown: (@MainActor (BootedSimulator) -> Void)? { section.support.shutDown ? section.onShutDown : nil }
    private var keep: (@MainActor (BootedSimulator) -> Void)? { section.support.keep ? section.onKeep : nil }
    private var showSession: (@MainActor (BootedSimulator) -> Void)? { section.owner(simulator) == nil ? nil : section.onShowSession }

    private var revealed: Bool {
        #if os(iOS)
        false
        #else
        shutDown != nil && (hovering || focused)
        #endif
    }

    private func row(_ presentation: SlotSimulatorPresentation) -> some View {
        HStack(spacing: Spacing.m) {
            tile.frame(width: Self.tileSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: presentation.name).lineLimit(1).truncationMode(.tail)
                Text(verbatim: subtitle(presentation)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if let chip = presentation.chip { SlotSimulatorChipView(chip: chip) }
            #if os(macOS)
            trailing(presentation)
            #endif
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: revealed)
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        .accessibilityIdentifier("build-queue-sim-\(presentation.id)")
        .accessibilityActions { menu }
        #if os(macOS)
        .padding(.horizontal, Spacing.xs)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary).opacity(hovering ? 1 : 0))
        #endif
    }

    private func subtitle(_ presentation: SlotSimulatorPresentation) -> String {
        #if os(iOS)
        presentation.compactSubtitle
        #else
        presentation.subtitle
        #endif
    }

    @ViewBuilder private var tile: some View {
        if let owner = section.owner(simulator), !simulator.outside {
            ProjectTile(icon: owner.tile.icon, tint: owner.tile.tint, image: owner.tile.image)
                .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
        } else {
            ProjectTile(icon: simulator.outside ? .symbol("questionmark") : .default, tint: nil)
                .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
        }
    }

    #if os(macOS)
    private func trailing(_ presentation: SlotSimulatorPresentation) -> some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: presentation.memory ?? "").font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .fixedSize()
                .opacity(revealed ? 0 : 1)
            if let shutDown {
                Button(String(localized: "Shut Down", bundle: #bundle), systemImage: "xmark.circle.fill") {
                    hovering = false
                    shutDown(simulator)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)
                .focused($focused)
                .help(Text("Shut down this simulator", bundle: #bundle))
                .accessibilityIdentifier("build-queue-sim-shutdown-\(presentation.id)")
            }
        }
    }
    #endif

    @ViewBuilder private var menu: some View {
        if let showSession {
            Button(String(localized: "Show in Session", bundle: #bundle)) { showSession(simulator) }
        }
        if let shutDown {
            Button(String(localized: "Shut Down", bundle: #bundle)) { shutDown(simulator) }
        }
        if let keep {
            Button(String(localized: "Keep Booted for 30 Minutes", bundle: #bundle)) { keep(simulator) }
        }
        Divider()
        Button(String(localized: "Copy UDID", bundle: #bundle)) { PlatformServices.copyText(simulator.udid) }
    }
}

/// The reason chip.
private struct SlotSimulatorChipView: View {
    let chip: SlotSimulatorChip

    var body: some View {
        Text(verbatim: chip.text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(text)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private var color: Color {
        switch chip.tint {
        case .green: .statusSuccess
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        case .orange: .statusWaiting
        }
    }

    private var text: AnyShapeStyle {
        switch chip.tint {
        case .gray: AnyShapeStyle(.secondary)
        case .orange: AnyShapeStyle(Color.statusWaitingText)
        case .green, .blue, .purple: AnyShapeStyle(color)
        }
    }
}

/// The simulators' meter bar: the share within the cap, then the share past it in orange; an empty track without a cap.
struct SlotSimulatorMeterBar: View {
    let meter: SlotSimulatorMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .frame(height: SidebarFooterMetrics.barHeight)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        Rectangle().fill(.purple).frame(width: proxy.size.width * meter.within)
                        Rectangle().fill(Color.statusWaiting).frame(width: proxy.size.width * meter.over)
                    }
                }
            }
            .clipShape(Capsule())
            .frame(maxWidth: .infinity)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: [meter.within, meter.over])
            .accessibilityHidden(true)
    }
}
