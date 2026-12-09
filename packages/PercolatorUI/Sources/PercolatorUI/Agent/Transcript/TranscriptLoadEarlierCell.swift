#if os(macOS)
import AppKit

/// The transcript's top row while older items are still on the daemon (#742: native, no hosting root): a small
/// bordered Load earlier button (`load-earlier`), centred, disabled with a spinner beside it while a page loads.
final class TranscriptLoadEarlierCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-load-earlier")
    /// The row's height: a small push button centred with `TranscriptGap.related` above and below (#1338: the first row
    /// under it has no space of its own above).
    static let height = 24 + 2 * TranscriptGap.related

    let button: NSButton
    private let spinner = NSProgressIndicator()
    var onPress: (() -> Void)?

    var isLoading = false {
        didSet {
            guard isLoading != oldValue else { return }
            button.isEnabled = !isLoading
            spinner.isHidden = !isLoading
            if isLoading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        button = NSButton(title: String(localized: "Load earlier", bundle: .module),
                          image: NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil) ?? NSImage(),
                          target: nil, action: nil)
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        button.imagePosition = .imageLeading
        button.setAccessibilityIdentifier("load-earlier")
        button.target = self
        button.action = #selector(pressed)
        button.sizeToFit()
        addSubview(button)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.sizeToFit()
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let size = button.frame.size
        let spinnerWidth = isLoading ? spinner.frame.width + Double(Spacing.s) : 0
        let x = ((bounds.width - size.width - spinnerWidth) / 2).rounded()
        button.frame.origin = CGPoint(x: x, y: ((bounds.height - size.height) / 2).rounded())
        spinner.frame.origin = CGPoint(x: button.frame.maxX + Double(Spacing.s),
                                       y: ((bounds.height - spinner.frame.height) / 2).rounded())
    }

    @objc private func pressed() { onPress?() }
}
#endif
