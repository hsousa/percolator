import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A language's logo (coloured, or tinted by the foreground style where its catalog entry is a template) or symbol, a
/// fixed square so labels line up. Decorative: the label beside it names the language.
struct CodeLanguageMark: View {
    nonisolated static let size: CGFloat = 16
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

/// A code block's top strip (#92): its language (`Languages.label`, nothing without a fence tag), the Wrap and Preview /
/// Source toggles (#859, caption, borderless, tinted while on; nil binding: not offered) and a copy button that writes
/// the whole code to `MessageActionContext.pasteboard` and flashes a checkmark.
struct CodeBlockHeader: View {
    let code: String
    let language: String?
    var wrap: Binding<Bool>?
    var previewing: Binding<Bool>?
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
                        .font(.callout).lineLimit(1).truncationMode(.tail)
                        .accessibilityIdentifier("code-block-language")
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let wrap { toggle(wrap, symbol: CodeBlockLayout.wrapSymbol, title: Text("Wrap", bundle: #bundle), id: "code-block-wrap") }
            if let previewing {
                toggle(previewing, symbol: CodeBlockLayout.previewSymbol(previewing: previewing.wrappedValue),
                       title: Text("Preview", bundle: #bundle), id: "code-block-preview")
            }
            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.callout)
                    .frame(minWidth: CodeBlockMetrics.headerRow, minHeight: CodeBlockMetrics.headerRow)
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
        .padding(.trailing, CodeBlockMetrics.headerTrailing)
        // At least the drawn header's row (macOS callout fits it); larger Dynamic Type only grows the row.
        .frame(minHeight: CodeBlockMetrics.headerRow)
        .padding(.top, CodeBlockMetrics.headerInset)
        .onDisappear { flash.reset() }
    }

    /// A header toggle: its glyph tinted while on, reading On / Off.
    private func toggle(_ isOn: Binding<Bool>, symbol: String, title: Text, id: String) -> some View {
        Button {
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { isOn.wrappedValue.toggle() }
        } label: {
            Image(systemName: symbol)
                .font(.callout)
                .frame(minWidth: CodeBlockMetrics.headerRow, minHeight: CodeBlockMetrics.headerRow)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isOn.wrappedValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(Text(isOn.wrappedValue ? "On" : "Off", bundle: #bundle))
        .accessibilityIdentifier(id)
    }

    private func copy() {
        context.pasteboard.setString(code)
        AccessibilityNotification.Announcement(String(localized: "Copied", bundle: #bundle)).post()
        flash.show("copy", animation: Motion.toggle(reduceMotion: reduceMotion))
    }
}
