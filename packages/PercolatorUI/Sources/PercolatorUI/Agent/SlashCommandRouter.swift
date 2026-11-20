import Foundation
import PercolatorProtocol

/// The commands the composer handles itself. Arguments are what follows the name, trimmed (nil when empty).
enum NativeCommand: Equatable, Sendable {
    case model(String?)
    case effort(String?)
    case permissions(String?)
    case terminal
    case clear

    /// The names, alphabetical.
    static let names = ComposerCommands.builtIn
}

/// The composer's own commands, for hosts that must recognise them outside a composer (a New Session prompt can't be
/// one: they act on a running session).
public enum ComposerCommands {
    /// The names without the slash, alphabetical.
    public static let builtIn = ["clear", "effort", "model", "permissions", "terminal"]
}

/// What a composer text is: one of the composer's own commands, a command claude lists (sent as a prompt), another
/// `/word` (sent anyway, after a notice) or ordinary text.
enum SlashRoute: Equatable, Sendable {
    case native(NativeCommand)
    case passThrough
    case unknown(String)
    case notACommand
}

/// Pure routing of the composer's text (`/model haiku`, `/clear`, `/review 12`, `/usr/bin/env`).
enum SlashCommandRouter {
    /// A command is the first word of the text when the text starts with `/` (no leading space) and the word is a name
    /// (a letter, then letters, digits, `-`, `_` or `:`), so a path such as `/usr/bin` is ordinary text. The composer's own
    /// names win over claude's list, matched ignoring case; claude's commands match exactly. While `known` is empty (claude
    /// hasn't reported its commands: the agent never ran, or `info` is unknown) no word can be called unknown, so a
    /// non-native one passes through with no notice.
    static func route(_ text: String, known: [String]) -> SlashRoute {
        guard text.hasPrefix("/") else { return .notACommand }
        let body = text.dropFirst()
        let word = body.prefix { !$0.isWhitespace }
        guard let first = word.first, first.isLetter, word.allSatisfy(isNameCharacter) else { return .notACommand }
        let name = String(word)
        let trimmed = body.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let argument = trimmed.isEmpty ? nil : trimmed
        switch name.lowercased() {
        case "model": return .native(.model(argument))
        case "effort": return .native(.effort(argument))
        case "permissions": return .native(.permissions(argument))
        case "terminal": return .native(.terminal)
        case "clear": return .native(.clear)
        default: break
        }
        if known.isEmpty { return .passThrough }
        return known.contains(name) ? .passThrough : .unknown(name)
    }

    /// The native commands the composer can run now (the popover lists these): the settings commands need the status bar's
    /// data and pick hook, `/terminal` and `/clear` their closures.
    static func availableNames(hasStatus: Bool, canOpenTerminal: Bool, canClear: Bool) -> [String] {
        NativeCommand.names.filter { name in
            switch name {
            case "clear": canClear
            case "terminal": canOpenTerminal
            default: hasStatus
            }
        }
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "-" || character == "_" || character == ":"
    }
}

/// One option of a bare `/model`, `/effort` or `/permissions`: what it shows and the settings picking it sends.
struct SlashChoice: Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let settings: AgentSettings
}

/// What the composer does with its text.
enum SlashAction: Equatable, Sendable {
    /// Send the text as a prompt.
    case send
    /// Send it as a prompt after telling the person `/name` isn't a command claude lists.
    case sendWithNotice(String)
    /// A validated `/model|/effort|/permissions <arg>`: send these settings to the status bar's `onPick`.
    case apply(AgentSettings)
    /// A bare settings command: offer these options inline.
    case choose(command: String, choices: [SlashChoice])
    /// A bad argument: show this inline and keep the draft.
    case reject(String)
    case openTerminal
    case clear
}

/// Validates a settings command's argument against what the status bar offers (the same models, levels and modes as its menus).
enum SlashSettingsResolver {
    private struct Option {
        let value: String
        let label: String
        let aliases: [String]
        let settings: AgentSettings
    }

    /// nil for `/terminal` and `/clear`, which have nothing to validate.
    static func resolve(_ command: NativeCommand, status: StatusBarModel) -> SlashAction? {
        switch command {
        case .model(let argument):
            let options = status.models.map {
                Option(value: $0.value, label: $0.displayName, aliases: [], settings: status.pickModel($0.value))
            }
            return outcome(argument, command: "model", noun: String(localized: "model", bundle: #bundle), options: options) {
                status.isClaude && isFullModelID($0) ? status.pickModel($0) : nil
            }
        case .effort(let argument):
            return outcome(argument, command: "effort", noun: String(localized: "effort level", bundle: #bundle), options: status.effortLevels.map {
                Option(value: $0, label: StatusBarModel.effortLabel($0), aliases: [], settings: status.pickEffort($0))
            })
        case .permissions(let argument):
            return outcome(argument, command: "permissions", noun: String(localized: "permission mode", bundle: #bundle), options: status.modes.map {
                Option(
                    value: $0, label: status.label(forMode: $0), aliases: status.isClaude && $0 == "manual" ? ["default"] : [],
                    settings: status.pickMode($0))
            })
        case .terminal, .clear:
            return nil
        }
    }

    /// A full Claude model id the catalog doesn't list (a dated or newer model, `claude-opus-4-1-20250805`, `claude-sonnet-4-5[1m]`):
    /// `claude-` (lowercase) then one or more ASCII letters, digits, `.`, `_`, `-`, `[` or `]`, nothing else (no spaces).
    /// `/model` applies it as typed for Claude only (claude itself refuses one it doesn't know); other providers need the id in their catalog.
    static func isFullModelID(_ text: String) -> Bool {
        text.wholeMatch(of: /claude-[A-Za-z0-9._\[\]-]+/) != nil
    }

    /// `unlisted` may accept an argument no option matches (applied as given); otherwise it is rejected.
    private static func outcome(
        _ argument: String?, command: String, noun: String, options: [Option],
        unlisted: (String) -> AgentSettings? = { _ in nil }
    ) -> SlashAction {
        guard let argument else {
            return .choose(command: command, choices: options.map { SlashChoice(id: $0.value, label: $0.label, settings: $0.settings) })
        }
        let wanted = normalized(argument)
        if let match = options.first(where: { ([$0.value, $0.label] + $0.aliases).contains { normalized($0) == wanted } }) {
            return .apply(match.settings)
        }
        if let settings = unlisted(argument) {
            return .apply(settings)
        }
        let valid = options.map(\.label).joined(separator: ", ")
        return .reject(String(localized: "“\(argument)” isn't a \(noun) here. Choose one of: \(valid).", bundle: #bundle))
    }

    /// Lowercased with everything but letters and digits dropped: "Accept edits", "acceptEdits" and "accept-edits" agree.
    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// The composer's decision for its text: routing plus validation, pure.
enum SlashCommandPlan {
    /// The command a send of `text` (planned as `action`) ran, for the usage count (#824): a native command (lowercased)
    /// unless its argument was rejected, or a provider command `known` lists; nil for text, an unknown `/word`, a
    /// command mid-prompt, and any non-native command while `known` is empty (a typo can't be told apart yet).
    static func usedCommand(for text: String, known: [String], action: SlashAction) -> String? {
        if case .reject = action { return nil }
        let name = String(text.dropFirst().prefix { !$0.isWhitespace })
        switch SlashCommandRouter.route(text, known: known) {
        case .native: return name.lowercased()
        case .passThrough: return known.contains(name) ? name : nil
        case .unknown, .notACommand: return nil
        }
    }

    /// `status` is nil when the composer has no status bar data or pick hook: settings commands are then sent as prompts, as
    /// are `/terminal` and `/clear` without their closures.
    static func action(for text: String, known: [String], status: StatusBarModel?, canOpenTerminal: Bool, canClear: Bool) -> SlashAction {
        switch SlashCommandRouter.route(text, known: known) {
        case .notACommand, .passThrough:
            return .send
        case .unknown(let name):
            return .sendWithNotice(name)
        case .native(let command):
            switch command {
            case .terminal: return canOpenTerminal ? .openTerminal : .send
            case .clear: return canClear ? .clear : .send
            case .model, .effort, .permissions:
                guard let status else { return .send }
                return SlashSettingsResolver.resolve(command, status: status) ?? .send
            }
        }
    }
}
