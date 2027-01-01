import AppKit
import PercolatorUI
import SwiftUI

/// The ⌘K palettes, at most one per window (#863). ⌘K over a window opens its palette, or closes the one it has.
@MainActor final class PalettePresenter {
    static let shared = PalettePresenter()

    private var open: [ObjectIdentifier: PalettePanelController] = [:]

    /// Opens a palette over `window` with the model `make` builds (`onClosed` once it closes), or closes the one it shows.
    func toggle(over window: NSWindow, onClosed: (@MainActor () -> Void)? = nil, make: () -> PaletteModel) {
        let key = ObjectIdentifier(window)
        if let shown = open[key] {
            shown.model.close()
            return
        }
        let controller = PalettePanelController(parent: window, model: make())
        open[key] = controller
        controller.onClosed = { [weak self] in
            self?.open[key] = nil
            onClosed?()
        }
        controller.show()
    }

    /// Closes the palette over `window`, if one is up.
    func close(over window: NSWindow) {
        open[ObjectIdentifier(window)]?.model.close()
    }

    /// The palette up over `window` now.
    func model(over window: NSWindow) -> PaletteModel? {
        open[ObjectIdentifier(window)]?.model
    }
}

/// One palette: a key glass panel, a child window of `parent` (moves and closes with it), casting `PaletteShadow`
/// shadow. It fades and zooms in from `PalettePanelMotion.scale` and back out (fade only under Reduce Motion). Esc, ⌘K
/// again or a click outside it in one of the app's windows close it (`PaletteModel.close`). Losing key status never does
/// (Spotlight, Raycast, a drag from another app, ⌘Tab): it takes key again from `parent` and on return to the app.
@MainActor final class PalettePanelController {
    let model: PaletteModel
    var onClosed: (() -> Void)?

    private weak var parent: NSWindow?
    let panel: PalettePanel
    /// Layer-backed holder of the card, `PaletteShadow.margin` larger all round (room for the shadow): the zoom is its
    /// `sublayerTransform`.
    private let container = PaletteMarginView()
    /// The glass's frame.
    private let card = NSView()
    private let glass = NSGlassEffectView()
    /// Behind the card: its shadows, cut out where the card is (glass would show them through and darken).
    private let shadow = PaletteShadowView()
    private var observers: [any NSObjectProtocol] = []
    private var clickMonitor: Any?
    private var closed = false

    /// The panel's height; the list scrolls inside it.
    static let height: CGFloat = 420
    /// The panel's top sits this fraction of the parent's height below the parent's top.
    static let topFraction: CGFloat = 0.16
    static let cornerRadius: CGFloat = 18

    init(parent: NSWindow, model: PaletteModel) {
        self.parent = parent
        self.model = model
        panel = PalettePanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The window's own shadow follows its rectangular frame, not the glass's corners: the card draws its own.
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.model = model
        glass.cornerRadius = Self.cornerRadius
        glass.contentView = NSHostingView(rootView: PaletteView(model: model))
        container.wantsLayer = true
        card.wantsLayer = true
        card.addSubview(glass)
        container.addSubview(shadow)
        container.addSubview(card)
        container.onClick = { [weak model] in model?.close() }
        panel.contentView = container
        model.onClose = { [weak self] in self?.close() }
    }

    func show() {
        guard let parent else { return }
        layout()
        panel.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        let motion = PalettePanelMotion(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        animate(alpha: 1, scale: (from: motion.hiddenScale, to: 1), duration: motion.appear, timing: .easeOut)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Another window the person returned to keeps its keys.
                    if let self, NSApp.keyWindow == nil || NSApp.keyWindow === self.parent { self.panel.makeKey() }
                }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.panel.makeKey() }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.close() }
            },
        ]
        // A local monitor sees this app's clicks only: never another app's, Spotlight's included.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, self.isOutside(event.window) { self.model.close() }
            }
            return event
        }
    }

    /// Whether a click in `window` is outside the palette: in `parent` (or a sheet or child of it) or in another of the
    /// app's main-capable windows. The panel, what hangs off it, and menus or auxiliary panels (Quick Look) are not.
    func isOutside(_ window: NSWindow?) -> Bool {
        guard var current = window else { return false }
        while current !== panel {
            if current === parent { return true }
            guard let owner = current.sheetParent ?? current.parent else { return current.canBecomeMain }
            current = owner
        }
        return false
    }

    private func layout() {
        guard let parent else { return }
        let frame = parent.frame
        let width = min(ContentWidth.palette, frame.width - 2 * Spacing.l)
        let height = min(Self.height, frame.height * (1 - Self.topFraction) - Spacing.l)
        let top = frame.maxY - frame.height * Self.topFraction
        let cardFrame = NSRect(x: frame.midX - width / 2, y: top - height, width: width, height: height)
        let margin = PaletteShadow.margin
        panel.setFrame(cardFrame.insetBy(dx: -margin, dy: -margin), display: true)
        card.frame = container.bounds.insetBy(dx: margin, dy: margin)
        container.card = card.frame
        glass.frame = card.bounds
        shadow.frame = container.bounds
        shadow.layout(card: card.frame, cornerRadius: Self.cornerRadius)
    }

    /// Fades the panel to `alpha` and zooms its glass about the centre over `duration`; `completion` after.
    private func animate(
        alpha: CGFloat, scale: (from: CGFloat, to: CGFloat), duration: Double, timing: CAMediaTimingFunctionName,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let bounds = container.bounds
        let zoom = { (factor: CGFloat) -> CATransform3D in
            var transform = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
            transform = CATransform3DScale(transform, factor, factor, 1)
            return CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
        }
        if let layer = container.layer, scale.from != scale.to {
            let animation = CABasicAnimation(keyPath: "sublayerTransform")
            animation.fromValue = zoom(scale.from)
            animation.toValue = zoom(scale.to)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: timing)
            layer.sublayerTransform = zoom(scale.to)
            layer.add(animation, forKey: "zoom")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    /// Called once, from the model's `onClose`: the palette is gone at once (keys, ⌘K, the presenter), the panel fades
    /// out after.
    private func close() {
        guard !closed else { return }
        closed = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        panel.model = nil
        panel.ignoresMouseEvents = true
        if let pressed = panel.commandReturnAt { HeldReturnGuard.start(pressedAt: pressed) }
        if let parent, parent.isVisible { parent.makeKey() }
        onClosed?()
        let motion = PalettePanelMotion(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let fadeOut = (from: CGFloat(1), to: motion.hiddenScale)
        animate(alpha: 0, scale: fadeOut, duration: motion.disappear, timing: .easeIn) { [panel, weak parent] in
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }
}

/// The panel's transparent margin around the card (room for its shadow): a click there is a click outside the palette.
/// A click on the card that no control took (the glass, a label, empty space) travels up the responder chain to here
/// too: it never closes the palette.
final class PaletteMarginView: NSView {
    var onClick: (() -> Void)?
    /// The card's frame, in this view's coordinates.
    var card: NSRect = .zero

    override func mouseDown(with event: NSEvent) {
        if Self.closes(at: convert(event.locationInWindow, from: nil), card: card) { onClick?() }
    }

    /// Only a click outside the card closes the palette.
    nonisolated static func closes(at point: NSPoint, card: NSRect) -> Bool { !card.contains(point) }
}

/// The card's shadows outside it only: each cast by an empty layer along the card's rounded rect, the whole masked
/// (even-odd) to everything but that rect, so nothing dark sits under the translucent glass.
final class PaletteShadowView: NSView {
    private let ambient = CALayer()
    private let contact = CALayer()
    private let cutout = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        PaletteShadow.ambient.apply(to: ambient)
        PaletteShadow.contact.apply(to: contact)
        cutout.fillRule = .evenOdd
        layer?.addSublayer(ambient)
        layer?.addSublayer(contact)
        layer?.mask = cutout
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Takes no clicks: the margin view's click (outside the palette) goes through.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func layout(card: NSRect, cornerRadius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = CGPath(roundedRect: card, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        for layer in [ambient, contact] {
            layer.frame = bounds
            layer.shadowPath = shape
        }
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addPath(shape)
        cutout.frame = bounds
        cutout.path = mask
        CATransaction.commit()
    }
}

/// The palette's two shadows along the glass's rounded rect: a large soft ambient one, a tight contact one for its edge.
struct PaletteShadow: Equatable {
    let opacity: Float
    let radius: CGFloat
    /// Downward offset (AppKit layers are unflipped: applied as negative y).
    let drop: CGFloat

    static let ambient = PaletteShadow(opacity: 0.2, radius: 22, drop: 10)
    static let contact = PaletteShadow(opacity: 0.12, radius: 3, drop: 1)
    /// The transparent room around the card: a layer shadow blurs out to about twice its radius, plus its drop.
    static let margin: CGFloat = 2 * ambient.radius + ambient.drop

    func apply(to layer: CALayer) {
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = opacity
        layer.shadowRadius = radius
        layer.shadowOffset = CGSize(width: 0, height: -drop)
    }
}

/// The palette's appear/disappear timing: a quick zoom from slightly smaller with the fade; Reduce Motion fades only.
struct PalettePanelMotion: Equatable {
    let hiddenScale: CGFloat
    let appear: Double
    let disappear: Double

    init(reduceMotion: Bool) {
        hiddenScale = reduceMotion ? 1 : 0.96
        appear = 0.18
        disappear = 0.12
    }
}

/// The palette's key panel: its keys go to the model first (`PaletteKeys`), what it leaves to the field.
final class PalettePanel: NSPanel {
    weak var model: PaletteModel?
    /// When it last got ⌘Return (event time), for `HeldReturnGuard`.
    private(set) var commandReturnAt: TimeInterval?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘-chords (⌘K, ⌘↵) reach the window before the main menu here. An app command's chord neither the palette nor its
    /// views take ends here: the menu never runs it behind the palette.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if HeldReturnGuard.isCommandReturn(event) { commandReturnAt = event.timestamp }
        if route(event) { return true }
        return super.performKeyEquivalent(with: event) || PaletteKeys.isAppShortcut(event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, route(event) { return }
        super.sendEvent(event)
    }

    /// The window's Esc (`cancelOperation`) when the field let it through.
    override func cancelOperation(_ sender: Any?) {
        model?.handle(.escape)
    }

    private func route(_ event: NSEvent) -> Bool {
        guard let model, event.type == .keyDown else { return false }
        // Marked text (an input method composing) keeps every key.
        if let editor = firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        guard let key = PaletteKeys.key(
            keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers,
            fieldEmpty: model.fieldText.isEmpty, showsForm: model.form != nil, showsComposer: model.newSession != nil && model.actionList == nil
        ) else { return false }
        return model.handle(key)
    }
}

/// AppKit key events → `PaletteKey`.
enum PaletteKeys {
    /// Whether `event` is a chord some app command has, in any focus scope. ⇧⌘[ reports "{" ignoring modifiers, so the
    /// key the ⌘ layer types counts too.
    static func isAppShortcut(_ event: NSEvent, registry: AppCommandRegistry = .builtIn) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags
        var modifiers: CommandShortcut.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let keys = [event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: .command)]
            .compactMap { $0?.lowercased() }
        return registry.commands.contains { command in
            guard let shortcut = command.shortcut, shortcut.modifiers == modifiers else { return false }
            return keys.contains(String(shortcut.key))
        }
    }

    /// `showsComposer` (New Session, #866): every key but ⌘K is the composer's (↵ creates, ↑/↓ and ⇥ edit, Esc closes its
    /// slash popover first); an Esc it leaves reaches the panel's `cancelOperation`.
    static func key(
        keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?, fieldEmpty: Bool, showsForm: Bool,
        showsComposer: Bool = false
    ) -> PaletteKey? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        let commandK = flags == [.command] && characters?.lowercased() == "k"
        guard !showsComposer else { return commandK ? .commandK : nil }
        switch (keyCode, flags) {
        case (126, []): return .up
        case (125, []): return .down
        case (36, []), (76, []): return .enter
        case (36, [.command]), (76, [.command]): return .commandEnter
        // In a form, ⇥ / ⇧⇥ move between its fields (the model keeps the focus) and ⌫ edits them.
        case (48, []): return .tab
        case (48, [.shift]): return showsForm ? .shiftTab : nil
        case (48, [.option]): return .optionTab
        case (51, []): return fieldEmpty && !showsForm ? .backspaceOnEmpty : nil
        case (53, []): return .escape
        // Add Project's folders (#916); the model ignores them on any other page.
        case (126, [.command]): return .commandUp
        case (125, [.command]): return .commandDown
        default:
            if flags == [.command], characters == "[" { return .historyBack }
            if flags == [.command], characters == "]" { return .historyForward }
            return flags == [.command] && characters?.lowercased() == "k" ? .commandK : nil
        }
    }
}
