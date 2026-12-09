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
    public let owner: @MainActor (BootedSimulator) -> SlotSimulatorOwner?
    public let support: SlotSimulatorSupport
    public let onShowSession: (@MainActor (BootedSimulator) -> Void)?
    public let onShutDown: (@MainActor (BootedSimulator) -> Void)?
    public let onKeep: (@MainActor (BootedSimulator) -> Void)?
    /// A row's click opens this in a popover anchored to it (the footer card); the closure closes it.
    public var detail: (@MainActor (BootedSimulator, _ dismiss: @escaping @MainActor () -> Void) -> AnyView)?
    /// Else a click (iOS: a tap, with a chevron) calls this; nil with `detail` nil, rows open nothing.
    public var onOpen: (@MainActor (BootedSimulator) -> Void)?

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

/// One booted simulator (`build-queue-sim-<udid>`), laid out as a job row: the device glyph leading, then the owner's
/// project tile and the device with its project beside it, over the reason chip, the session and (Mac) the memory. On
/// the Mac hovering or focusing shows ✕ (`build-queue-sim-shutdown-<udid>`) in place of the glyph. iOS: the memory sits
/// in the subtitle and the row's swipe actions are the host's. The context menu is the same on both. A click opens the detail
/// (`SlotSimulatorSection.detail|onOpen`; iOS shows a chevron). Its own `TimelineView` ticks the chip.
public struct SlotSimulatorRow: View {
    /// The project tile's size on line 1 (a job row's).
    static let tileSize: CGFloat = 14
    /// The leading glyph's column (a job row's).
    static let leadingWidth: CGFloat = 16

    private let simulator: BootedSimulator
    private let section: SlotSimulatorSection
    /// Its detail popover shows.
    private let isOpen: Bool
    private let onClick: (@MainActor () -> Void)?
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ simulator: BootedSimulator, in section: SlotSimulatorSection) {
        var onClick: (@MainActor () -> Void)?
        if let open = section.onOpen { onClick = { open(simulator) } }
        self.init(simulator, in: section, isOpen: false, onClick: onClick)
    }

    init(_ simulator: BootedSimulator, in section: SlotSimulatorSection, isOpen: Bool, onClick: (@MainActor () -> Void)?) {
        self.simulator = simulator
        self.section = section
        self.isOpen = isOpen
        self.onClick = onClick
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
            leading(presentation).frame(width: Self.leadingWidth)
            VStack(alignment: .leading, spacing: 1) {
                // The device keeps its width; only the project gives way.
                HStack(spacing: Spacing.s) {
                    tile
                    Text(verbatim: presentation.name).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    if let project = presentation.project {
                        Text(verbatim: "·").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(verbatim: project).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                // The chip leads the session line so the title line holds only the device and its project.
                HStack(spacing: Spacing.s) {
                    if let chip = presentation.chip { SlotSimulatorChipView(chip: chip) }
                    Text(verbatim: subtitle(presentation)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.tail)
                    #if os(macOS)
                    Spacer(minLength: Spacing.s)
                    if let memory = presentation.memory {
                        Text(verbatim: memory).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    #endif
                }
            }
            #if os(iOS)
            Spacer(minLength: 0)
            if onClick != nil {
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            #endif
        }
        .contentShape(Rectangle())
        // The ✕ takes its click first; anywhere else opens the details.
        .onTapGesture {
            hovering = false
            onClick?()
        }
        .onHover { hovering = $0 }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: revealed)
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        .accessibilityIdentifier("build-queue-sim-\(presentation.id)")
        .accessibilityActions {
            if let onClick { Button(String(localized: "Show Details", bundle: #bundle)) { onClick() } }
            menu
        }
        #if os(macOS)
        .padding(.horizontal, Spacing.xs)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isOpen ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(.quaternary))
                .opacity(isOpen || hovering ? 1 : 0))
        #endif
    }

    private func subtitle(_ presentation: SlotSimulatorPresentation) -> String {
        #if os(iOS)
        presentation.compactSubtitle
        #else
        presentation.subtitle
        #endif
    }

    /// The owner's project tile on line 1, as a job row's.
    @ViewBuilder private var tile: some View {
        if let owner = section.owner(simulator), !simulator.outside {
            ProjectTile(icon: owner.tile.icon, tint: owner.tile.tint, image: owner.tile.image)
                .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
        } else {
            ProjectTile(icon: simulator.outside ? .symbol("questionmark") : .default, tint: nil)
                .environment(\.sidebarGeometry, .macTile(side: Self.tileSize))
        }
    }

    /// The device glyph; on the Mac, with Shut Down, the ✕ over it while revealed (a job row's Cancel).
    @ViewBuilder private func leading(_ presentation: SlotSimulatorPresentation) -> some View {
        let glyph = Image(systemName: presentation.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        #if os(macOS)
        if let shutDown {
            ZStack {
                glyph.opacity(revealed ? 0 : 1)
                Button(String(localized: "Shut Down", bundle: #bundle), systemImage: "xmark.circle") {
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
        } else {
            glyph
        }
        #else
        glyph
        #endif
    }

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
struct SlotSimulatorChipView: View {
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
