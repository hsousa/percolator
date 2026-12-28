import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Everything the surface asks of its host (the Mac tab): device choice persists through the daemon's tab record,
/// screenshots end on the client Mac's pasteboard/disk.
public struct SimulatorSurfaceActions {
    public var pick: @MainActor (SimulatorPickerSections.Pick) -> Void
    public var shutDown: @MainActor () -> Void
    /// After the in-surface confirmation.
    public var erase: @MainActor () -> Void
    public var press: @MainActor (SimulatorButton) -> Void
    public var rotate: @MainActor () -> Void
    /// Hinge angle in degrees (0...180) of a foldable device.
    public var fold: @MainActor (Double) -> Void
    public var screenshot: @MainActor (_ optionDown: Bool) -> Void
    public var control: @MainActor (SimulatorSetting, String) -> Void
    public var recover: @MainActor () -> Void
    /// = recover (re-hello).
    public var retryAccessibility: @MainActor () -> Void
    public var retryDecode: @MainActor () -> Void
    public var toastAttach: @MainActor () -> Void
    public var toastSave: @MainActor () -> Void
    public var toastReveal: @MainActor () -> Void
    /// The toast's "Full resolution" toggle (true = fetch/use the full capture).
    public var toastFullResolution: @MainActor (Bool) -> Void
    /// The client-local "Show device frame" toggle (#351; the host persists it, `ClientSceneState.simulatorShowsFrame`).
    public var setShowsFrame: @MainActor (Bool) -> Void
    /// The speaker button: the sound of the test run that holds the device (#1612).
    public var setSound: @MainActor (_ on: Bool) -> Void

    public init(
        pick: @escaping @MainActor (SimulatorPickerSections.Pick) -> Void,
        shutDown: @escaping @MainActor () -> Void,
        erase: @escaping @MainActor () -> Void,
        press: @escaping @MainActor (SimulatorButton) -> Void,
        rotate: @escaping @MainActor () -> Void,
        screenshot: @escaping @MainActor (_ optionDown: Bool) -> Void,
        control: @escaping @MainActor (SimulatorSetting, String) -> Void,
        recover: @escaping @MainActor () -> Void,
        retryAccessibility: @escaping @MainActor () -> Void,
        retryDecode: @escaping @MainActor () -> Void,
        toastAttach: @escaping @MainActor () -> Void,
        toastSave: @escaping @MainActor () -> Void,
        toastReveal: @escaping @MainActor () -> Void,
        toastFullResolution: @escaping @MainActor (Bool) -> Void,
        fold: @escaping @MainActor (Double) -> Void,
        setShowsFrame: @escaping @MainActor (Bool) -> Void = { _ in },
        setSound: @escaping @MainActor (_ on: Bool) -> Void = { _ in }
    ) {
        self.pick = pick; self.shutDown = shutDown; self.erase = erase; self.press = press; self.rotate = rotate
        self.screenshot = screenshot; self.control = control; self.recover = recover
        self.retryAccessibility = retryAccessibility; self.retryDecode = retryDecode
        self.toastAttach = toastAttach; self.toastSave = toastSave; self.toastReveal = toastReveal
        self.toastFullResolution = toastFullResolution; self.fold = fold
        self.setShowsFrame = setShowsFrame; self.setSound = setSound
    }
}

/// What the surface shows, from the session's and stream's observed state (pure; the view only lays it out).
struct SimulatorSurfaceModel: Equatable {
    var label: SimulatorDeviceLabel
    var sections: SimulatorPickerSections
    var toolbar: SimulatorToolbarState
    var controls: SimulatorControlsModel
    /// Read-back values (none known: all nil).
    var values: SimulatorSettingValues
    var overlay: SimulatorOverlay
    var content: SimulatorOverlayContent?

    static func make(
        phase: SimulatorSession.Phase, udid: String?, devices: [SimulatorDevice], deviceState: SimulatorDeviceState?,
        attachment: SimulatorAttached?, attachError: String?, mode: SimulatorStream.Mode, decode: SimulatorStream.Decode,
        listProblem: String? = nil
    ) -> SimulatorSurfaceModel {
        // `udid`'s entry, as `SimulatorSession.device`.
        let device = udid.flatMap { udid in devices.first { $0.udid == udid } }
        let label = SimulatorDeviceLabel.make(device, hasUDID: udid != nil)
        let overlay = SimulatorOverlay.make(phase: phase, device: device, deviceState: deviceState, mode: mode, decode: decode,
                                            attachError: attachError)
        let retry = offersStreamRetry(phase: phase, mode: mode, hasAttachment: attachment != nil)
        return SimulatorSurfaceModel(
            label: label, sections: .make(devices: devices, current: udid, listProblem: listProblem),
            toolbar: .make(device: device, state: deviceState, attached: attachment != nil),
            controls: .make(state: deviceState), values: deviceState?.settings ?? SimulatorSettingValues(), overlay: overlay,
            content: SimulatorOverlayContent.make(overlay, label: label, device: device, hasUDID: udid != nil,
                                                  offersStreamRetry: retry))
    }

    /// The lane stopped (`normal`/`detached`) while the session still holds its attachment: nothing restarts on its own
    /// until the next attachment, so the spinner offers Retry (`SimulatorStream.retry`).
    static func offersStreamRetry(phase: SimulatorSession.Phase, mode: SimulatorStream.Mode, hasAttachment: Bool) -> Bool {
        phase == .live && mode == .waiting && hasAttachment
    }

    /// What the picture shows. Ring and lane are drawn upright (portrait framebuffer, orientation 0): the device group
    /// turns them by `pictureDegrees` (#349), the value the touch layer maps with (the ring header's and the lane
    /// config's orientation are never used).
    enum Picture: Equatable {
        case ring(name: String, generation: Int)
        case lane
        case none
    }

    static func picture(mode: SimulatorStream.Mode) -> Picture {
        switch mode {
        case .ring(let name, let generation): .ring(name: name, generation: generation)
        case .lane: .lane
        case .waiting, .noPicture: .none
        }
    }

    /// The ONE orientation for the picture and the touch layer (clockwise; 0 before any state).
    static func pictureDegrees(_ deviceState: SimulatorDeviceState?) -> Int { deviceState?.orientationDegrees ?? 0 }

    /// The picture sits between the measured top and bottom bars (their heights include their padding); a non-finite or
    /// negative measurement counts as 0.
    static func pictureInsets(toolbarHeight: CGFloat, bottomBarHeight: CGFloat) -> EdgeInsets {
        EdgeInsets(top: measured(toolbarHeight), leading: 0, bottom: measured(bottomBarHeight), trailing: 0)
    }

    /// The screenshot toast's bottom padding: right above the bottom bar (whose height holds its own top padding), never
    /// less than `Spacing.m` from the pane edge.
    static func toastBottomInset(bottomBarHeight: CGFloat) -> CGFloat {
        max(Spacing.m, measured(bottomBarHeight))
    }

    private static func measured(_ height: CGFloat) -> CGFloat { height.isFinite ? max(0, height) : 0 }

    /// The touch layer's picture size (the attach answer's unrotated width/height; a lane's decoder may be downscaled but
    /// keeps the aspect): only over a shown picture (ring or lane) with nothing covering it, else nil (no layer).
    static func inputPixelSize(overlay: SimulatorOverlay, mode: SimulatorStream.Mode, attachment: SimulatorAttached?) -> CGSize? {
        guard overlay == .none, let attachment, attachment.width > 0, attachment.height > 0 else { return nil }
        switch mode {
        case .ring, .lane: return CGSize(width: attachment.width, height: attachment.height)
        case .waiting, .noPicture: return nil
        }
    }

    /// Where the picture and its device frame go inside `available` (the area between the bars, #351): the attach
    /// answer's unrotated size (whatever covers the picture: the frame stays while an overlay shows), turned by
    /// `pictureDegrees`. `.zero` without a usable size: the picture then fills the area unframed. Never changes
    /// `inputPixelSize`: the touch layer sits inside `screen`, whose aspect is the picture's, so its mapping is the same.
    /// `orientationDegrees`: nil = `pictureDegrees` (the final, displayed layout); 0 = the upright one the device group
    /// draws (`deviceGroup`).
    static func frameLayout(device: SimulatorDevice?, deviceState: SimulatorDeviceState?, attachment: SimulatorAttached?,
                            available: CGSize, showsFrame: Bool, orientationDegrees: Int? = nil) -> SimulatorFrameLayout {
        guard let attachment, attachment.width > 0, attachment.height > 0 else { return .zero }
        return SimulatorFrameLayout.make(
            frames: deviceState?.frames, deviceName: device?.name ?? "", foldable: deviceState?.foldable == true,
            hinge: deviceState?.hinge, litScreen: deviceState?.litScreen, pixelSize: CGSize(width: attachment.width, height: attachment.height),
            orientationDegrees: orientationDegrees ?? pictureDegrees(deviceState), available: available, showsFrame: showsFrame)
    }

    /// What the surface lays out, attached or not: `frameLayout`, or (no usable size) the whole `available` area as an
    /// unframed screen: the final (unzoomed) rect, which the device group (`deviceGroup`) turned equals; the touch layer
    /// sits at the drawn one (`SimulatorSurfaceScene.hitMap`, #292). One view structure whatever the attachment does,
    /// so the picture (ring/video view, touch layer, keyboard focus) keeps its identity while the attachment comes and
    /// goes.
    static func screenLayout(device: SimulatorDevice?, deviceState: SimulatorDeviceState?, attachment: SimulatorAttached?,
                             available: CGSize, showsFrame: Bool) -> SimulatorFrameLayout {
        let layout = frameLayout(device: device, deviceState: deviceState, attachment: attachment, available: available,
                                 showsFrame: showsFrame)
        return layout == .zero ? .unframed(available: available) : layout
    }

    /// The frame the device state picks, whatever the size (`SimulatorFrameLayout.pickedFrameID`).
    static func pickedFrameID(_ deviceState: SimulatorDeviceState?) -> String? {
        SimulatorFrameLayout.pickedFrameID(frames: deviceState?.frames, foldable: deviceState?.foldable == true,
                                           hinge: deviceState?.hinge, litScreen: deviceState?.litScreen)
    }

    /// The frame `layout` draws (its PNG to load), nil when it draws none.
    static func activeFrame(_ layout: SimulatorFrameLayout, in deviceState: SimulatorDeviceState?) -> SimulatorFrame? {
        guard let id = layout.activeFrameID else { return nil }
        return deviceState?.frames?.first { $0.id == id }
    }

    /// The picture fades under a blocking overlay or an open controls sheet (the overlay itself never fades).
    static func dimmed(_ overlay: SimulatorOverlay, sheetOpen: Bool) -> Bool {
        if sheetOpen { return true }
        switch overlay {
        case .fused, .notBooted, .attachFailed, .decodeFailed, .elsewhere: return true
        case .none, .connecting, .noPicture, .unavailable: return false
        }
    }

    /// Where the persistent controls panel shows: nowhere unless pinned and enabled (a device that stops being booted
    /// hides it; a popover is not a placement), else docked or a sheet by the surface's width.
    static func controlsPlacement(state: SimulatorControlsState, enabled: Bool, width: Double)
        -> SimulatorControlsModel.Presentation? {
        guard state == .pinned, enabled else { return nil }
        return SimulatorControlsModel.presentation(width: width)
    }

    /// The Controls button turning disabled resets the controls state, so re-enabling never reopens.
    static func closesControls(enabled: Bool) -> Bool { !enabled }
}

/// One overlay's look: container id, words, and its one button.
struct SimulatorOverlayContent: Equatable {
    enum Action: Equatable {
        /// `actions.recover` (fused worker, refused attach).
        case recover
        /// `actions.retryDecode` (`SimulatorStream.retry`).
        case retryDecode, showHere, retryStream

        var id: String {
            switch self {
            case .recover: "simulator-recover"
            case .retryDecode: "simulator-decode-retry"
            case .showHere: "simulator-show-here"
            case .retryStream: "simulator-stream-retry"
            }
        }

        var title: String {
            switch self {
            case .recover: String(localized: "Recover", bundle: #bundle)
            case .retryDecode, .retryStream: String(localized: "Retry", bundle: #bundle)
            case .showHere: String(localized: "Show Here", bundle: #bundle)
            }
        }
    }

    var id: String
    var title: String?
    var message: String?
    var systemImage: String?
    var showsProgress = false
    var action: Action?

    static func make(
        _ overlay: SimulatorOverlay, label: SimulatorDeviceLabel, device: SimulatorDevice?, hasUDID: Bool,
        offersStreamRetry: Bool
    ) -> SimulatorOverlayContent? {
        switch overlay {
        case .none:
            return nil
        case .connecting:
            return SimulatorOverlayContent(id: "simulator-connecting", showsProgress: true,
                                           action: offersStreamRetry ? .retryStream : nil)
        case .notBooted:
            return notBooted(label: label, device: device, hasUDID: hasUDID)
        case .noPicture:
            return SimulatorOverlayContent(id: "simulator-no-picture", title: String(localized: "No picture", bundle: #bundle),
                                           systemImage: "rectangle.slash")
        case .fused:
            return SimulatorOverlayContent(
                id: "simulator-fused", title: String(localized: "The simulator helper stopped", bundle: #bundle),
                message: String(localized: "It crashed repeatedly. Recover starts it again.", bundle: #bundle),
                systemImage: "exclamationmark.triangle", action: .recover)
        case .attachFailed(let message):
            return SimulatorOverlayContent(
                id: "simulator-attach-failed", title: String(localized: "Can't show \(label.title)", bundle: #bundle),
                message: message, systemImage: "exclamationmark.triangle", action: .recover)
        case .decodeFailed:
            return SimulatorOverlayContent(
                id: "simulator-decode-failed", title: String(localized: "The video stream can't be decoded", bundle: #bundle),
                systemImage: "exclamationmark.triangle", action: .retryDecode)
        case .elsewhere:
            return SimulatorOverlayContent(
                id: "simulator-elsewhere", title: String(localized: "Showing in another window", bundle: #bundle),
                systemImage: "macwindow.on.rectangle", action: .showHere)
        case .unavailable(let message):
            return SimulatorOverlayContent(
                id: "simulator-unavailable", title: String(localized: "Simulators unavailable", bundle: #bundle),
                message: message, systemImage: "iphone.slash")
        }
    }

    /// Worded from the device's boot state: a booting device is never "shut down".
    private static func notBooted(label: SimulatorDeviceLabel, device: SimulatorDevice?, hasUDID: Bool) -> SimulatorOverlayContent {
        let id = "simulator-not-booted"
        guard let device else {
            return hasUDID
                ? SimulatorOverlayContent(
                    id: id, title: String(localized: "This simulator is no longer available", bundle: #bundle),
                    message: String(localized: "Choose another from the device menu.", bundle: #bundle), systemImage: "iphone.slash")
                : SimulatorOverlayContent(
                    id: id, title: String(localized: "No simulator chosen", bundle: #bundle),
                    message: String(localized: "Choose one from the device menu.", bundle: #bundle), systemImage: "iphone")
        }
        switch device.state {
        case .booting:
            return SimulatorOverlayContent(id: id, title: String(localized: "\(label.title) is starting up", bundle: #bundle),
                                           showsProgress: true)
        case .shuttingDown:
            return SimulatorOverlayContent(id: id, title: String(localized: "\(label.title) is shutting down", bundle: #bundle),
                                           showsProgress: true)
        case .shutdown:
            return SimulatorOverlayContent(
                id: id, title: String(localized: "\(label.title) is shut down", bundle: #bundle),
                message: String(localized: "Boot it from the device menu.", bundle: #bundle), systemImage: "power")
        case .booted, .unknown:
            return SimulatorOverlayContent(
                id: id, title: String(localized: "\(label.title) isn't running", bundle: #bundle),
                message: String(localized: "Boot it from the device menu.", bundle: #bundle), systemImage: "power")
        }
    }
}

/// What covers the picture (`SimulatorOverlayContent`); its button runs the matching surface action.
struct SimulatorOverlayView: View {
    let content: SimulatorOverlayContent
    let actions: SimulatorSurfaceActions

    var body: some View {
        VStack(spacing: Spacing.l) {
            if content.showsProgress { ProgressView().controlSize(.large) }
            if let systemImage = content.systemImage {
                Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            if let title = content.title {
                Text(verbatim: title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            }
            if let message = content.message {
                Text(verbatim: message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let action = content.action {
                Button { run(action) } label: { Text(verbatim: action.title) }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier(action.id)
            }
        }
        .padding(Spacing.xxl)
        .frame(maxWidth: ContentWidth.statePanel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(content.id)
    }

    private func run(_ action: SimulatorOverlayContent.Action) {
        switch action {
        case .recover: actions.recover()
        case .retryDecode, .showHere, .retryStream: actions.retryDecode()
        }
    }
}

/// The simulator tab (#290): the picture (This Mac's ring or a remote lane), what covers it, the floating top bar and
/// bottom bar (#353, the picture padded by both), the controls (a popover from the top bar; pinned: docked when wide, a sheet when narrow) and the
/// screenshot toast (above the bottom bar).
public struct SimulatorSurface: View {
    /// Where the device's controls are: the surface's own top bar and bottom capsule (the Mac), or the host's nav bar
    /// (iOS, #1264: published as `paneBar`, the device drawn frameless), or the full-screen cover's pill (iOS, #1266:
    /// published the same way without the device chip, the screen edge to edge).
    public enum Chrome: Equatable, Sendable { case inPane, navigationBar, fullScreen }

    private let session: SimulatorSession
    private let stream: SimulatorStream
    private let decoder: LaneDecoder?
    private let toast: SimulatorScreenshotToastModel
    private let isLocalHost: Bool
    private let actions: SimulatorSurfaceActions
    /// The device frame is drawn (#351; client-local, the host's scene state).
    private let showsFrame: Bool
    /// A frame's PNG (`SimulatorSession.frameImage(for:)`); nil = draw the fallback bezel.
    private let frameImage: @MainActor (SimulatorFrame) async -> Data?
    private let chrome: Chrome
    /// Notes mode (#1648); nil: not here (full screen).
    private let notes: SimulatorSurfaceNotes?
    @State private var controls: SimulatorControlsState
    @State private var confirmErase = false
    @State private var toolbarHeight: CGFloat = 0
    @State private var bottomBarHeight: CGFloat = 0
    /// True while a rotate/fold eases (#349): the touch layer ignores new pointer gestures meanwhile.
    @State private var settling = SimulatorPoseSettling()
    /// The pose the picture last settled on (set after each change, so the body that first shows a new pose still sees
    /// the old one and eases to it).
    @State private var settledPose: SimulatorPoseState?
    /// Zoom and pan (#292; per tab, never saved: back to fit on another device).
    @State private var zoom = SimulatorZoom.fit
    /// The picture area's last layout, for the toolbar's and keys' zoom actions.
    @State private var zoomFrame = SimulatorZoomFrame()
    @State private var pinchBase: SimulatorZoom?
    @State private var dragBase: SimulatorZoom?
    @State private var zoomHintDismissed = false
    /// The bottom bar's Pointer (#1544; per tab, never saved, off once the device has none).
    @State private var usesPointer = false
    private var pointerToggle: Binding<Bool>? {
        #if os(macOS)
        $usesPointer
        #else
        nil
        #endif
    }
    /// What a foldable is drawn as (#292), eased through `SimulatorFold.plan`.
    @State private var foldDriver = SimulatorFoldDriver(perform: SimulatorSurface.performFold)
    /// Each foldable screen's turn when last lit (`SimulatorFold.remember`): a swinging screen keeps it.
    @State private var screenDegrees: [SimulatorFrameScreen: Int] = [:]
    /// The frame whose PNG the device group draws (`SimulatorFramedScreen.onDrawnImage`): frame buttons only over it.
    @State private var drawnFrameImage: String?
    /// The ring picture shared with a foldable's moving half.
    @State private var mirror = SimulatorPictureMirror()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    public init(session: SimulatorSession, stream: SimulatorStream, decoder: LaneDecoder?, toast: SimulatorScreenshotToastModel,
                isLocalHost: Bool, showsFrame: Bool, frameImage: @escaping @MainActor (SimulatorFrame) async -> Data?,
                actions: SimulatorSurfaceActions, chrome: Chrome = .inPane, notes: SimulatorSurfaceNotes? = nil) {
        self.init(session: session, stream: stream, decoder: decoder, toast: toast, isLocalHost: isLocalHost, actions: actions,
                  controls: .hidden, showsFrame: showsFrame, frameImage: frameImage, chrome: chrome, notes: notes)
    }

    /// `controls`: the panel's starting state (tests).
    init(session: SimulatorSession, stream: SimulatorStream, decoder: LaneDecoder?, toast: SimulatorScreenshotToastModel,
         isLocalHost: Bool, actions: SimulatorSurfaceActions, controls: SimulatorControlsState, showsFrame: Bool = true,
         frameImage: @escaping @MainActor (SimulatorFrame) async -> Data? = { _ in nil }, chrome: Chrome = .inPane,
         notes: SimulatorSurfaceNotes? = nil) {
        self.session = session
        self.stream = stream
        self.decoder = decoder
        self.toast = toast
        self.isLocalHost = isLocalHost
        self.actions = actions
        self.controls = controls
        self.showsFrame = showsFrame
        self.frameImage = frameImage
        self.chrome = chrome
        self.notes = notes
    }

    private var isNoting: Bool { notes?.model.isActive == true }
    /// What the picture leaves free at the bottom.
    private var bottomHeight: CGFloat { chrome == .inPane ? bottomBarHeight : isNoting ? notes?.panelHeight ?? 0 : 0 }

    /// The device frame is drawn: never in the nav-bar chrome (iOS inline is the bare screen, its corners kept).
    private var drawsFrame: Bool { chrome == .inPane && showsFrame }

    private var model: SimulatorSurfaceModel {
        .make(phase: session.phase, udid: session.key.udid, devices: session.devices, deviceState: session.deviceState,
              attachment: session.attachment, attachError: session.attachError, mode: stream.mode, decode: stream.decode,
              listProblem: session.listProblem)
    }

    public var body: some View {
        let model = model
        GeometryReader { proxy in
            let placement = SimulatorSurfaceModel.controlsPlacement(
                state: controls, enabled: model.toolbar.controls, width: Double(proxy.size.width))
            let barWidth = SimulatorToolbarLayout.toolbarWidth(
                paneWidth: Double(proxy.size.width), docked: placement == .docked,
                dockedWidth: Double(ContentWidth.simulatorControlsDocked))
            HStack(spacing: 0) {
                ZStack(alignment: .top) {
                    framedPicture(model.overlay)
                        .opacity(SimulatorSurfaceModel.dimmed(model.overlay, sheetOpen: placement == .sheet) ? 0.4 : 1)
                        .padding(SimulatorSurfaceModel.pictureInsets(toolbarHeight: toolbarHeight, bottomBarHeight: bottomHeight))
                        // Without bars in the pane (the nav bar holds them), a margin keeps the screen off its edges.
                        .padding(chrome == .navigationBar ? Spacing.m : 0)
                        .overlay { if let content = model.content { SimulatorOverlayView(content: content, actions: actions) } }
                        .overlay { if let notes, !isShown(model.overlay) {
                            SimulatorNoteWithoutPicture(notes: notes)
                                .padding(SimulatorSurfaceModel.pictureInsets(toolbarHeight: toolbarHeight, bottomBarHeight: bottomHeight))
                        } }
                    if chrome != .inPane {
                        // Without the bars the overlay would be the surface's only element, and SwiftUI would merge its
                        // id (`simulator-no-picture`, …) into `simulator-surface`.
                        SimulatorControlsPanel.placementAnchor
                    }
                    // Before the top bar's column, so an open controls sheet draws over it.
                    if chrome == .inPane {
                        bottomBar(model, width: barWidth)
                            .animation(Motion.toggle(reduceMotion: reduceMotion), value: isNoting)
                            .padding(Spacing.m)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    VStack(spacing: 0) {
                        if chrome == .inPane {
                            VStack(spacing: 0) {
                                SimulatorToolbar(label: model.label, state: model.toolbar,
                                                 layout: .make(width: barWidth),
                                                 sections: model.sections,
                                                 current: session.key.udid, controls: $controls, controlsModel: model.controls,
                                                 values: model.values, showsFrame: showsFrame, actions: actions,
                                                 onConfirmErase: { confirmErase = true },
                                                 onShowPicker: { Task { await session.refreshOwnership() } },
                                                 zoom: zoomActions(enabled: zoomEnabled(model.overlay)),
                                                 inlineZoom: SimulatorToolbarLayout.showsInlineZoom(width: barWidth),
                                                 width: barWidth,
                                                 notes: notes)
                                .padding(Spacing.m)
                                if let notes { SimulatorNotesNotice(notes: notes) }
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { toolbarHeight = $0 }
                        }
                        if placement == .sheet {
                            // The placement id sits on its own group around the panel (which keeps `simulator-controls-panel`).
                            ZStack {
                                SimulatorControlsPanel.placementAnchor
                                SimulatorControlsPanel(model: model.controls, values: model.values, showsFrame: showsFrame,
                                                       offersFrame: chrome == .inPane, actions: actions, pinned: true,
                                                       onPin: unpin, onClose: close)
                            }
                            .frame(maxWidth: ContentWidth.simulatorControlsSheet)
                            .glassEffect(in: .rect(cornerRadius: 16))
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("simulator-controls-sheet")
                            .padding([.horizontal, .bottom], Spacing.m)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        Spacer(minLength: 0)
                    }
                    if zoom.pans && !zoomHintDismissed && toast.toast == nil {
                        SimulatorZoomHint { withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { zoomHintDismissed = true } }
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, SimulatorSurfaceModel.toastBottomInset(bottomBarHeight: bottomHeight))
                            // Its own animation: a container `.animation(value: pans)` would ease the zoom step that
                            // crossed fit too (a pinch must follow the fingers).
                            .transition(.opacity.animation(Motion.toggle(reduceMotion: reduceMotion)))
                    }
                    if let shown = toast.toast {
                        SimulatorScreenshotToast(
                            toast: shown, canReveal: SimulatorScreenshotFlow.canReveal(saved: shown.savedURL),
                            actions: actions, onDismiss: { toast.dismiss() })
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding([.horizontal, .top], Spacing.m)
                            .padding(.bottom, SimulatorSurfaceModel.toastBottomInset(bottomBarHeight: bottomHeight))
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                if placement == .docked {
                    Divider()
                    ZStack {
                        SimulatorControlsPanel.placementAnchor
                        SimulatorControlsPanel(model: model.controls, values: model.values, showsFrame: showsFrame,
                                               offersFrame: chrome == .inPane, actions: actions, pinned: true,
                                               onPin: unpin, onClose: close)
                    }
                    .frame(width: ContentWidth.simulatorControlsDocked)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("simulator-controls-docked")
                    .transition(.move(edge: .trailing))
                }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: placement)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: toast.toast?.id)
            .modifier(NavigationBarChrome(
                chrome: chrome, session: session, model: model, controls: $controls, zoom: zoomActions(enabled: zoomEnabled(model.overlay)),
                paneWidth: Double(proxy.size.width), notes: notes, actions: actions,
                onConfirmErase: { confirmErase = true }, onShowPicker: { Task { await session.refreshOwnership() } }))
        }
        // Another device: back to fit.
        .onChange(of: session.key.udid) {
            zoom = .fit
            usesPointer = false
            screenDegrees = [:]
            // Another device is drawn from scratch (never planned from the last device's pose).
            foldDriver.update(to: nil, reduceMotion: reduceMotion)
            foldDriver.update(to: SimulatorFold.target(session.deviceState), reduceMotion: reduceMotion)
        }
        // Which devices are the session's own, asked ahead of the picker (and again when it opens).
        .task(id: OwnershipAsk(session: ObjectIdentifier(session), link: session.linkGeneration,
                               devices: session.devices.map(\.udid))) {
            await session.refreshOwnership()
        }
        // A device that stops being booted closes the panel for good (it never pops back unasked).
        .onChange(of: model.toolbar.controls) { _, enabled in
            controls = controls.whenEnabled(enabled)
        }
        .onChange(of: model.toolbar.pointer) { _, offered in if !offered { usesPointer = false } }
        // The device refused or lost its pointer: the mouse is a finger again.
        .onChange(of: session.pointerFailures) { usesPointer = false }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-surface")
        .alert(Text("Erase content and settings?", bundle: #bundle), isPresented: $confirmErase) {
            Button(role: .destructive) { actions.erase() } label: { Text("Erase", bundle: #bundle) }
                .accessibilityIdentifier("simulator-erase-confirm")
            Button(role: .cancel) {} label: { Text("Cancel", bundle: #bundle) }
        } message: {
            Text("Everything on \(model.label.title) is deleted. This can't be undone.", bundle: #bundle)
        }
    }

    /// The nav-bar chrome (#1264): the controls published for the host's bar, keyed by what they show.
    private struct NavigationBarChrome: ViewModifier {
        let chrome: Chrome
        let session: SimulatorSession
        let model: SimulatorSurfaceModel
        @Binding var controls: SimulatorControlsState
        let zoom: SimulatorZoomActions
        let paneWidth: Double
        let notes: SimulatorSurfaceNotes?
        let actions: SimulatorSurfaceActions
        let onConfirmErase: @MainActor () -> Void
        let onShowPicker: @MainActor () -> Void

        func body(content: Content) -> some View {
            if chrome != .inPane {
                // The device under the pane's title (#1262).
                content.paneBar(id: ObjectIdentifier(session), key: key, subtitle: model.label.title) {
                    SimulatorPaneBar(model: model, current: session.key.udid, controls: $controls, zoom: zoom, paneWidth: paneWidth, notes: notes,
                                     fullScreen: chrome == .fullScreen, actions: actions, onConfirmErase: onConfirmErase,
                                     onShowPicker: onShowPicker)
                }
            } else {
                content
            }
        }

        private var key: SimulatorPaneBarKey {
            SimulatorPaneBarKey(label: model.label, sections: model.sections, current: session.key.udid,
                                bar: .make(state: model.toolbar, zoom: zoom.buttons, paneWidth: paneWidth, fullScreen: chrome == .fullScreen,
                                           notes: notes?.item),
                                controls: model.controls,
                                values: model.values, controlsState: controls, hinge: model.toolbar.hinge,
                                paneWidthIsWide: SimulatorPaneBarModel.chipShowsName(paneWidth: paneWidth))
        }
    }

    /// What a new `simulator.list` ask follows: another device model, a new link or another device list.
    private struct OwnershipAsk: Equatable {
        let session: ObjectIdentifier
        let link: Int
        let devices: [String]
    }

    /// Zoom works, and notes lie, over a shown picture with nothing covering it.
    private func zoomEnabled(_ overlay: SimulatorOverlay) -> Bool { isShown(overlay) }

    private func isShown(_ overlay: SimulatorOverlay) -> Bool {
        SimulatorSurfaceModel.inputPixelSize(overlay: overlay, mode: stream.mode, attachment: session.attachment) != nil
    }

    private func unpin() { withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = controls.pinToggled } }

    private func close() { withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = .hidden } }

    /// Tap, drag and scroll over the shown picture (nothing covering it); the session's queue gates and numbers them.
    /// Host keystrokes to the device: one `simulator.text` per text-then-keys group, in order.
    static func forward(_ actions: [SimulatorKeyAction], to session: SimulatorSession) {
        for call in SimulatorKeyMapping.requests(actions) { session.type(text: call.text, keys: call.keys) }
    }

    /// The picture in its device frame (#351), laid out in the area between the bars; without a usable picture size it
    /// fills that area unframed. One view structure whatever the attachment does (no branch): a reconnect never rebuilds
    /// the picture, its touch layer or its keyboard focus. The device group (#349) is drawn upright and turned/scaled as
    /// one unit; the touch layer stays OUTSIDE it (AppKit hit-tests ignore SwiftUI transforms), at the
    /// visible part of the drawn screen (`SimulatorSurfaceScene.hitMap`), gated while the pose settles, a fold runs or the
    /// drawn screen isn't lit yet. Zoom (#292) scales and pans the group about the area's centre; the area clips it.
    /// A foldable is drawn as the fold driver says (`SimulatorFold`), the picture mirrored onto the moving half.
    private func framedPicture(_ overlay: SimulatorOverlay) -> some View {
        GeometryReader { area in
            let scene = SimulatorSurfaceModel.scene(
                device: session.device, deviceState: session.deviceState, attachment: session.attachment,
                drawn: foldDriver.drawn, zoom: zoom, available: area.size, showsFrame: drawsFrame, displayScale: displayScale,
                knownDegrees: screenDegrees)
            let pose = SimulatorPoseState.make(deviceState: scene.deviceState, hasAttachment: session.attachment != nil,
                                               showsFrame: drawsFrame)
            let isSettling = settling.isSettlingPose(settledPose: settledPose, pose: pose) || foldDriver.isRunning || scene.pending
            let visible = scene.hitMap.visibleScreenRect
            let frame = SimulatorZoomFrame(content: scene.content, area: area.size, actualSize: scene.actualSizeScale)
            ZStack(alignment: .topLeading) {
                #if os(iOS)
                // iOS: the area's gestures sit under the picture, never over the touch layer (a recognizer above it
                // would cancel its fingers).
                Color.clear
                    .contentShape(.rect)
                    .gesture(pinch(frame, screen: visible))
                    .simultaneousGesture(pan(frame, screen: visible))
                #endif
                SimulatorFramedScreen(group: scene.group, showsFrame: drawsFrame,
                                      frame: SimulatorSurfaceModel.activeFrame(scene.group.upright, in: scene.deviceState),
                                      allFrames: session.deviceState?.frames ?? [],
                                      deviceName: session.device?.name ?? "", loadImage: frameImage,
                                      poseDuration: SimulatorPoseChange.turnDuration(from: settledPose, to: pose, reduceMotion: reduceMotion),
                                      fold: scene.fold, mirror: scene.fold == nil ? nil : mirrorPicture, pending: scene.pending,
                                      onDrawnImage: { drawnFrameImage = $0 }, screen: { picture })
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                #if os(iOS)
                .allowsHitTesting(false)
                #endif
                inputLayer(overlay, scene: scene, isSettling: isSettling)
                    .frame(width: visible.width, height: visible.height)
                    .position(x: visible.midX, y: visible.midY)
                SimulatorFrameButtons(
                    buttons: SimulatorSurfaceModel.frameButtons(scene: scene, drawnImage: drawnFrameImage),
                    isEnabled: model.toolbar.lock && session.canSendInput && !isSettling
                        && SimulatorSurfaceModel.inputPixelSize(overlay: overlay, mode: stream.mode, attachment: session.attachment) != nil,
                    press: actions.press)
                if let notes, isShown(overlay) {
                    SimulatorNotesMarks(notes: notes, hitMap: scene.hitMap, panelTop: panelTop(notes, area), isSettling: isSettling)
                }
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
            .clipped()
            #if os(macOS)
            .contentShape(.rect)
            .gesture(pinch(frame, screen: visible))
            .simultaneousGesture(pan(frame, screen: visible))
            #endif
            .modifier(NotesLift(notes: notes, hitMap: scene.hitMap, panelTop: notes.map { panelTop($0, area) } ?? .infinity))
            .onAppear { settledPose = pose }
            .onChange(of: pose) { old, new in
                settling.poseChanged(from: old, to: new, reduceMotion: reduceMotion)
                settledPose = new
            }
            .onChange(of: session.deviceState, initial: true) { _, state in
                screenDegrees = SimulatorFold.remember(screenDegrees, state)
                notes?.model.contentMoved()
            }
            .onChange(of: SimulatorFold.target(session.deviceState), initial: true) { _, target in
                foldDriver.update(to: target, reduceMotion: reduceMotion)
            }
            .onChange(of: frame, initial: true) { _, frame in
                zoomFrame = frame
                zoom = zoom.clamped(content: frame.content, area: frame.area)
            }
        }
    }

    /// The panel's top in the area's coordinates.
    private func panelTop(_ notes: SimulatorSurfaceNotes, _ area: GeometryProxy) -> CGFloat {
        notes.panelTop - area.frame(in: .named(SimulatorSurfaceNotes.space)).minY
    }

    /// Its own body: pins never re-run the surface's.
    private struct NotesLift: ViewModifier {
        let notes: SimulatorSurfaceNotes?
        let hitMap: SimulatorHitMap
        let panelTop: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            let lift = notes.map { SimulatorNotesMarks.lift($0, hitMap: hitMap, panelTop: panelTop) } ?? 0
            content.offset(y: -lift).animation(Motion.toggle(reduceMotion: reduceMotion), value: lift)
        }
    }

    /// The device's buttons, or the notes' composer in their place.
    @ViewBuilder private func bottomBar(_ model: SimulatorSurfaceModel, width: Double) -> some View {
        #if os(macOS)
        if let notes, isNoting {
            SimulatorNotesBar(notes: notes, width: width).transition(.opacity)
        } else {
            deviceBar(model, width: width).transition(.opacity)
        }
        #else
        deviceBar(model, width: width)
        #endif
    }

    private func deviceBar(_ model: SimulatorSurfaceModel, width: Double) -> some View {
        SimulatorBottomBar(state: model.toolbar, layout: .make(width: width, foldable: model.toolbar.foldable), actions: actions,
                           usesPointer: pointerToggle)
    }

    /// Trackpad pinch over the area around the screen: zooms about where it started. Over the screen the touch layer
    /// reports the pinch itself (`onMagnify`); a gesture starting there is left to it, never applied twice.
    private func pinch(_ frame: SimulatorZoomFrame, screen: CGRect) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard SimulatorZoom.areaGestureApplies(start: value.startLocation, screen: screen, ongoing: pinchBase != nil) else { return }
                let base = pinchBase ?? zoom
                pinchBase = base
                zoom = base.zoomed(to: base.scale * value.magnification, anchor: value.startLocation,
                                   content: frame.content, area: frame.area)
            }
            .onEnded { _ in pinchBase = nil }
    }

    /// A drag on the area around the device pans while zoomed in. One starting over the screen is the device's (the
    /// touch layer's ⌘-drag pans there): this gesture sees it too and leaves it alone.
    private func pan(_ frame: SimulatorZoomFrame, screen: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard SimulatorZoom.areaGestureApplies(start: value.startLocation, screen: screen, ongoing: dragBase != nil),
                      let base = dragBase ?? (zoom.pans ? zoom : nil) else { return }
                dragBase = base
                zoom = base.panned(by: value.translation, content: frame.content, area: frame.area)
            }
            .onEnded { _ in dragBase = nil }
    }

    @ViewBuilder private func inputLayer(_ overlay: SimulatorOverlay, scene: SimulatorSurfaceScene, isSettling: Bool) -> some View {
        if let size = SimulatorSurfaceModel.inputPixelSize(overlay: overlay, mode: stream.mode, attachment: session.attachment) {
            SimulatorInputLayer(
                pixelSize: size, orientationDegrees: SimulatorSurfaceModel.pictureDegrees(session.deviceState),
                isEnabled: session.canSendInput, isSettling: isSettling, send: { [session] touch in session.send(touch) },
                sendText: { [session] actions in Self.forward(actions, to: session) })
            .zooming(hitMap: scene.hitMap, pansOnScroll: zoom.pans,
                     onPan: { delta in zoom = zoom.panned(by: delta, content: zoomFrame.content, area: zoomFrame.area) },
                     onMagnify: { factor, anchor in
                         zoom = zoom.zoomed(by: factor, anchor: anchor, content: zoomFrame.content, area: zoomFrame.area)
                     },
                     onZoomKey: { key in zoomKey(key) })
            #if os(macOS)
            .pointing(usesPointer) { [session] event in session.send(event) }
            .noting(notes.flatMap { notes in notes.model.isActive ? PageNotesInput(model: notes.model) { notes.focus.message += 1 } : nil },
                    focusRequests: notes?.focus.page ?? 0)
            #else
            .noting(notes.flatMap { notes in
                notes.model.isActive
                    ? PageNotesTouchInput(model: notes.model, focusRequests: notes.focus.page) { notes.focus.message += 1 } : nil
            })
            #endif
            .accessibilityHidden(true)
        }
    }

    // MARK: Zoom (#292)

    private func zoomActions(enabled: Bool) -> SimulatorZoomActions {
        SimulatorZoomActions(buttons: .make(zoom: zoom, enabled: enabled),
                             zoomIn: { zoomKey(.zoomIn) }, zoomOut: { zoomKey(.zoomOut) }, fit: { zoomKey(.fit) },
                             actualSize: { setZoom(zoom.actualSize(scale: zoomFrame.actualSize, content: zoomFrame.content, area: zoomFrame.area)) })
    }

    private func zoomKey(_ key: SimulatorZoomKey) {
        switch key {
        case .zoomIn: setZoom(zoom.zoomedIn(content: zoomFrame.content, area: zoomFrame.area))
        case .zoomOut: setZoom(zoom.zoomedOut(content: zoomFrame.content, area: zoomFrame.area))
        case .fit: setZoom(.fit)
        }
    }

    /// A button or key zoom eases (a pinch or pan follows the fingers at once).
    private func setZoom(_ next: SimulatorZoom) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { zoom = next }
    }

    /// The fold driver's changes: `duration` eases the bend, nil applies at once.
    @MainActor static func performFold(_ duration: TimeInterval?, _ change: () -> Void) {
        if let duration {
            withAnimation(.easeInOut(duration: duration)) { change() }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { change() }
        }
    }

    /// The picture again for a foldable's moving half (the ring shares its surface; the lane feeds a second layer).
    private var mirrorPicture: AnyView? {
        switch SimulatorSurfaceModel.picture(mode: stream.mode) {
        case .ring:
            #if os(macOS)
            AnyView(SimulatorMirrorView(mirror: mirror))
            #else
            nil  // iOS is never This Mac: no ring
            #endif
        case .lane: decoder.map { AnyView(SimulatorVideoMirrorView(decoder: $0)) }
        case .none: nil
        }
    }

    /// Upright (orientation 0): the device group turns it.
    @ViewBuilder private var picture: some View {
        switch SimulatorSurfaceModel.picture(mode: stream.mode) {
        #if os(macOS)
        case .ring(let name, let generation):
            SimulatorRingView(ringName: name, generation: generation,
                              orientationDegrees: 0,
                              onRingReplaced: { [stream] in Task { @MainActor in stream.ringReplaced() } },
                              onRingLost: { [stream] in Task { @MainActor in stream.ringLost() } },
                              mirror: mirror)
        #else
        case .ring:
            Color.clear  // iOS is never This Mac: no ring
        #endif
        case .lane:
            if let decoder {
                SimulatorVideoView(decoder: decoder, orientationDegrees: 0)
            } else {
                Color.clear
            }
        case .none:
            Color.clear
        }
    }
}
