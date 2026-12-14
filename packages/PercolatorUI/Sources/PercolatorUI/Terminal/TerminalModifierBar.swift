#if os(iOS)
import UIKit

/// The iOS terminal's keys over the software keyboard (#443): draws `TerminalModifierBarModel` (esc, ctrl, alt, tab,
/// arrows, `~ | / -`). ctrl/alt show armed filled and locked filled with a ring; every rule is the model's. macOS has
/// no twin: a Mac keyboard has these keys.
@MainActor
final class TerminalModifierBar: UIInputView, UIInputViewAudioFeedback {
    private(set) var model = TerminalModifierBarModel()
    /// What a key sends, as if typed.
    var send: (([UInt8]) -> Void)?
    /// The program's cursor-key mode (DECCKM), read per press.
    var applicationCursor: () -> Bool = { false }
    /// ctrl/alt held or released: the renderer mirrors them into SwiftTerm's own modifiers, which apply them to keyboard
    /// letters.
    var onModifiersChange: ((_ control: Bool, _ alternate: Bool) -> Void)?
    private var buttons: [TerminalBarKey: UIButton] = [:]

    var enableInputClicksWhenVisible: Bool { true }

    /// The bar's height when shown.
    let shownHeight: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 44 : 52
    /// Collapsed to nothing (a hardware keyboard, `TerminalModifierBarModel.showsBar`); the responder reloads its input
    /// views after a change.
    var isCollapsed = false {
        didSet {
            guard isCollapsed != oldValue else { return }
            isHidden = isCollapsed
            frame.size.height = isCollapsed ? 0 : shownHeight
            invalidateIntrinsicContentSize()
        }
    }

    /// What it takes of the keyboard area now.
    var currentHeight: CGFloat { isCollapsed ? 0 : shownHeight }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: currentHeight) }

    init() {
        super.init(frame: .zero, inputViewStyle: .keyboard)
        frame.size.height = shownHeight
        autoresizingMask = [.flexibleWidth]
        build()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A bar key tapped (a test seam for the button action).
    func press(_ key: TerminalBarKey, at now: ContinuousClock.Instant = .now) {
        UIDevice.current.playInputClick()
        if let bytes = model.press(key, applicationCursor: applicationCursor(), at: now) { send?(bytes) }
        refresh()
    }

    /// A key typed on the keyboard took SwiftTerm's modifiers: armed ones are spent here too.
    func keyboardTyped() {
        model.typed()
        refresh()
    }

    private func build() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        for (index, group) in TerminalBarKey.groups.enumerated() {
            if index > 0 { row.addArrangedSubview(separator()) }
            for key in group { row.addArrangedSubview(button(for: key)) }
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    private func button(for key: TerminalBarKey) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = key.title
        configuration.cornerStyle = .medium
        configuration.baseBackgroundColor = .systemBackground
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.press(key) })
        button.accessibilityLabel = key.accessibilityLabel
        button.accessibilityIdentifier = key.accessibilityIdentifier
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        buttons[key] = button
        return button
    }

    private func separator() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return line
    }

    /// Redraws ctrl/alt and tells the renderer what they hold.
    private func refresh() {
        style(.control, model.control.state)
        style(.alternate, model.alternate.state)
        onModifiersChange?(model.control.isActive, model.alternate.isActive)
    }

    private func style(_ key: TerminalBarKey, _ state: TerminalModifierLatch.State) {
        guard let button = buttons[key], var configuration = button.configuration else { return }
        configuration.baseBackgroundColor = state == .off ? .systemBackground : .tintColor
        configuration.baseForegroundColor = state == .off ? .label : .white
        configuration.background.strokeColor = state == .locked ? .white : .clear
        configuration.background.strokeWidth = state == .locked ? 2 : 0
        button.configuration = configuration
        button.accessibilityValue = switch state {
        case .off: nil
        case .armed: String(localized: "On for the next key", bundle: .module)
        case .locked: String(localized: "Locked", bundle: .module)
        }
    }
}
#endif
