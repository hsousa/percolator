import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A language's logo (coloured, or tinted by the foreground style where its catalog entry is a template) or symbol, a
/// fixed square so labels line up. Decorative: the label beside it names the language.
struct CodeLanguageMark: View {
    nonisolated static let size: CGFloat = 14
    let mark: Languages.Mark

    var body: some View {
        image.scaledToFit()
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
    }

    private var image: Image {
        switch mark {
        // The catalog's rendering intent decides: coloured logos keep their colours, templates take the label's style.
        case .asset(let name): Image(name, bundle: .module).resizable()
        case .symbol(let symbol): Image(systemName: symbol).resizable()
        }
    }

    /// The catalog's image of this name; nil when the catalog has none (tests check every logo ships).
    nonisolated static func bundledImage(_ name: String) -> PlatformImage? {
        #if os(macOS)
        Bundle.module.image(forResource: name)
        #else
        UIImage(named: name, in: .module, with: nil)
        #endif
    }
}

/// A code block's top strip (#92): its language (`Languages.label`, nothing without a fence tag) and a copy button that
/// writes the whole code to `MessageActionContext.pasteboard` and flashes a checkmark.
struct CodeBlockHeader: View {
    let code: String
    let language: String?
    @Environment(\.messageActionContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flash = ConfirmationFlash()
    private var copied: Bool { flash.shown != nil }

    var body: some View {
        HStack(spacing: Spacing.s) {
            if let label = Languages.label(for: language) {
                HStack(spacing: Spacing.xs) {
                    if let mark = Languages.mark(for: language) { CodeLanguageMark(mark: mark) }
                    Text(verbatim: label)
                        .font(.caption).lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("code-block-language")
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.caption)
                    .frame(minWidth: CodeBlockMetrics.headerHeight, minHeight: CodeBlockMetrics.headerHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(Text("Copy Code", bundle: #bundle))
            .accessibilityLabel(Text("Copy Code", bundle: #bundle))
            .accessibilityValue(copied ? Text("Copied", bundle: #bundle) : Text(verbatim: ""))
            .accessibilityIdentifier("code-block-copy")
        }
        .padding(.leading, CodeBlockMetrics.padding)
        .padding(.trailing, Spacing.xs)
        // At least the drawn header's height (macOS caption fits it); larger Dynamic Type only grows the row.
        .frame(minHeight: CodeBlockMetrics.headerHeight)
        .onDisappear { flash.reset() }
    }

    private func copy() {
        context.pasteboard.setString(code)
        AccessibilityNotification.Announcement(String(localized: "Copied", bundle: #bundle)).post()
        flash.show("copy", animation: Motion.toggle(reduceMotion: reduceMotion))
    }
}
