import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Find in the tab's page, under its toolbar (local and remote tabs): Return and ⌘G next, with ⇧ the previous one, Escape
/// and Done close it and give the page the keys back. The page highlights the matches itself.
struct BrowserFindBar: View {
    let model: BrowserFindModel
    let isLoading: Bool
    /// The field took the keys.
    let onFocus: () -> Void
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var text: Binding<String> { Binding(get: { model.text }, set: { model.setText($0) }) }

    var body: some View {
        VStack(spacing: 0) {
            if model.isShown { bar.transition(.opacity) }
        }
        .clipped()
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.isShown)
        .onChange(of: isLoading) { _, loading in if loading { model.pageChanged() } }
    }

    private var bar: some View {
        HStack(spacing: Spacing.s) {
            TextField("Find in page", text: text)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit { model.step(back: NSApp.currentEvent?.modifierFlags.contains(.shift) == true) }
                .onKeyPress(.escape) {
                    model.close()
                    return .handled
                }
                .onChange(of: model.fieldFocusRequests) { takeKeys() }
                .onChange(of: fieldFocused) { _, focused in if focused { onFocus() } }
                .task {
                    // One turn later, as the address field: focus set while the field is first attached is dropped.
                    guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                    takeKeys()
                }
                .accessibilityIdentifier("browser-find-field")
            if let status = BrowserFindStatus.text(model.found) {
                Text(status)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityIdentifier("browser-find-status")
            }
            Group {
                Button("Previous Match", systemImage: "chevron.up") { model.step(back: true) }
                    .help("Previous Match")
                    .accessibilityIdentifier("browser-find-previous")
                Button("Next Match", systemImage: "chevron.down") { model.step(back: false) }
                    .help("Next Match")
                    .accessibilityIdentifier("browser-find-next")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(BarSymbol.font)
            .disabled(!BrowserFindStatus.canStep(text: model.text, model.found))
            Button("Done") { model.close() }
                .accessibilityIdentifier("browser-find-done")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.bottom, Spacing.xs)
    }

    /// Also selects the text, so typing replaces it.
    private func takeKeys() {
        fieldFocused = true
        Task { @MainActor in
            guard fieldFocused, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
            editor.selectAll(nil)
        }
    }
}
