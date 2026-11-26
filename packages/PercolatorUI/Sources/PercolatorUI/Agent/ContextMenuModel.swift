import Foundation
import SwiftUI

/// The context gauge's menu (#935): header, Compact, Clear, then Usage & limits (always, drawn by the view). Pure rules:
/// which commands the provider offers, and when they are disabled.
struct ContextMenuModel: Equatable {
    struct Item: Equatable {
        var title: String
        var enabled: Bool
    }

    /// `68k of 200k used · 34%`.
    var header: String
    /// Sends `/compact`; nil: the provider's command list lacks it.
    var compact: Item?
    /// The composer's own `/clear` (`agent.clear`); nil: the provider's command list lacks it, or no host hook.
    var clear: Item?

    /// What Compact sends. A running turn takes it queued behind the turn (the daemon's prompt queue), so it stays enabled.
    static let compactPrompt = "/compact"

    /// - Parameters:
    ///   - providerListsCommands: the provider reports slash commands (`ProviderInfo.slashCommands`). One that doesn't
    ///     (Codex) has a New Chat instead of Clear, since the composer's `/clear` is the only one it can run.
    ///   - known: the agent's united command list (names without the slash); empty while nothing was reported yet, then
    ///     no command can be called missing.
    ///   - canClear: the host runs `agent.clear`.
    ///   - disabled: the composer's reason (`.terminal`, `.providerUnavailable`): the person can only watch.
    ///   - isTurnActive: `agent.clear` is refused while a turn runs and never interrupts it.
    static func make(
        header: String, providerListsCommands: Bool, known: [String], canClear: Bool,
        disabled: ComposerDisabledReason?, isTurnActive: Bool
    ) -> ContextMenuModel {
        let lists = providerListsCommands && !known.isEmpty
        let compact: Item? = providerListsCommands && (!lists || known.contains("compact"))
            ? Item(title: String(localized: "Compact", bundle: #bundle), enabled: disabled == nil) : nil
        let clearListed = !providerListsCommands || !lists || known.contains("clear")
        let clear: Item? = canClear && clearListed
            ? Item(
                title: providerListsCommands ? String(localized: "Clear", bundle: #bundle) : String(localized: "New Chat", bundle: #bundle),
                enabled: disabled == nil && !isTurnActive)
            : nil
        return ContextMenuModel(header: header, compact: compact, clear: clear)
    }
}

/// A short message over the agent surface (#935) for a command that failed outside the composer, so the composer's own
/// error notice (and its Retry) never shows it. Shared by both apps.
@MainActor @Observable
final class ActionToastModel {
    private(set) var message: String?

    func dismiss() { message = nil }

    func show(_ text: String) { message = text }

    /// Runs a send that answers false when refused: the refusal's text (`failure`, else a generic one) shows.
    func runSend(_ send: @MainActor () async -> Bool, failure: @MainActor () -> String?) async {
        await run {
            guard await send() else {
                throw ContextActionFailure(message: failure() ?? String(localized: "The command didn't go through.", bundle: #bundle))
            }
        }
    }

    /// Runs `work`; a throw shows its text.
    func run(_ work: @MainActor () async throws -> Void) async {
        do { try await work() } catch { message = ErrorMessage.text(for: error) }
    }
}

/// A refusal that is already a sentence.
struct ContextActionFailure: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// The toast (#935): a capsule over the surface's bottom edge with the failure and a close button.
struct ActionToast: View {
    let model: ActionToastModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let message = model.message {
                HStack(spacing: Spacing.m) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
                    Text(verbatim: message).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Button { model.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help(String(localized: "Dismiss", bundle: #bundle))
                        .accessibilityLabel(Text("Dismiss", bundle: .module))
                        .accessibilityIdentifier("action-toast-dismiss")
                }
                .font(.callout)
                .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.m)
                .background(.regularMaterial, in: .capsule)
                .overlay(Capsule().strokeBorder(.separator))
                .padding(.horizontal, Spacing.xl)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("action-toast")
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { model.dismiss() }
                }
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.message)
    }
}
