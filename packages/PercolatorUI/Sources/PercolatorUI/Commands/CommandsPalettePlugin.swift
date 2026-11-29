import Foundation
import PercolatorClient

/// The palette's Commands section: the registry's enabled commands, with the shortcut each answers to here.
@MainActor public final class CommandsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(
        id: "commands", title: String(localized: "Commands", bundle: #bundle), order: 20)

    public let id = "commands"
    public let sections = [CommandsPalettePlugin.section]
    private let registry: AppCommandRegistry
    private let context: CommandContext
    private let target: any AppCommandTarget

    public init(registry: AppCommandRegistry, context: CommandContext, target: any AppCommandTarget) {
        self.registry = registry
        self.context = context
        self.target = target
    }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        let target = target
        return registry.commands.filter { $0.inPalette && $0.isAvailable(in: self.context) }.map { command in
            PaletteItem(
                id: "command:\(command.id)", title: command.title(self.context), symbol: command.symbol, section: Self.section.id,
                keywords: command.keywords, shortcut: registry.activeShortcut(for: command, in: self.context)?.displayText,
                // A command with a page of its own (New Session) opens it here; any other runs (the palette closes).
                actions: [PaletteAction(id: "run", title: String(localized: "Run", bundle: #bundle), effect: .pushPage {
                    if let page = target.palettePage(forCommand: command.id) { return page }
                    command.run(target)
                    return nil
                })])
        }
    }

    /// Before anything is typed the commands show too (the palette is also where to discover them).
    public func emptyStateItems(in context: PaletteContext) -> [PaletteItem] { items(in: context) }
}
