import Foundation
import PercolatorClient
import PercolatorProtocol

/// The settings chip's rules (#1072): its label (the model, plus only what differs from a new session in this project),
/// the spoken summary, and the mode ⇧⇥ moves to.
extension StatusBarModel {
    /// The effort level, only while it differs from a new session's (hidden while that default is unknown).
    var nonDefaultEffort: String? {
        guard showsEffort, let effort = checkedEffort, let defaultEffort, effort != defaultEffort else { return nil }
        return effort
    }

    /// The mode, only while it differs from a new session's. With that default unknown, Claude's built-in `manual` stands
    /// for it; another provider's mode always shows.
    var nonDefaultMode: String? {
        guard showsModes, let mode = checkedMode, mode != (defaultMode ?? (isClaude ? "manual" : nil)) else { return nil }
        return mode
    }

    /// The model's name, else the provider's (a provider without a catalog).
    var chipTitle: String { showsModels ? modelLabel : providerName }

    /// "Opus", "Opus · Plan", "Opus · Max · Bypass permissions". `compact` (ladder step ①): just the title, the mode
    /// being a glyph (`chipGlyph`) and the effort gone.
    func chipText(compact: Bool) -> String {
        guard !compact else { return chipTitle }
        return [chipTitle, nonDefaultEffort.map { Self.effortLabel($0) }, nonDefaultMode.map { label(forMode: $0) }]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// The compact chip's glyph: the non-default mode's.
    var chipGlyph: String? { nonDefaultMode.map { Self.modeSymbol($0) } }

    /// Everything the menu holds, spoken: "Model Opus, Effort High, Permissions Plan".
    var settingsSummary: String {
        [
            showsModels ? String(localized: "Model \(modelLabel)", bundle: #bundle) : nil,
            showsEffort ? String(localized: "Effort \(effortLabel)", bundle: #bundle) : nil,
            showsModes ? String(localized: "Permissions \(modeLabel)", bundle: #bundle) : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }

    /// A short description of one of Claude's modes; nil for another provider's.
    func modeDescription(_ mode: String) -> String? {
        guard isClaude else { return nil }
        return switch Self.normalizedMode(mode) {
        case "manual": String(localized: "Asks first", bundle: #bundle)
        case "acceptEdits": String(localized: "Edits without asking", bundle: #bundle)
        case "plan": String(localized: "Read-only", bundle: #bundle)
        case "auto": String(localized: "Classifier decides", bundle: #bundle)
        case "bypassPermissions": String(localized: "Never asks", bundle: #bundle)
        default: nil
        }
    }

    /// The mode ⇧⇥ moves to: the next of `modes`, wrapping, never one that runs unattended (the menu alone picks those).
    /// Nil with no other mode to go to.
    var nextCycledMode: String? { nextCycledMode(after: checkedMode) }

    /// `nextCycledMode` counting from `mode` (still never `checkedMode` itself).
    func nextCycledMode(after mode: String?) -> String? {
        let start = mode.flatMap { modes.firstIndex(of: $0) } ?? -1
        return modes.indices.lazy
            .map { modes[(start + 1 + $0) % modes.count] }
            .first { $0 != checkedMode && !isUnattended(mode: $0) }
    }
}
