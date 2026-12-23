import PercolatorClient
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct CommandsPalettePluginTests {
    static let palette = PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")])
    let log = CommandLog()

    func plugin(_ context: CommandContext, registry: AppCommandRegistry = .builtIn) -> CommandsPalettePlugin {
        CommandsPalettePlugin(registry: registry, context: context, target: log)
    }

    func item(_ id: String, in plugin: CommandsPalettePlugin) -> PaletteItem? {
        plugin.items(in: Self.palette).first { $0.id == "command:\(id)" }
    }

    @Test func listsEnabledCommandsWithTheirShortcuts() throws {
        let plugin = plugin(.session)
        let diff = try #require(item("show-diff", in: plugin))
        #expect(diff.title == "Show Diff")
        #expect(diff.shortcut == "⌘D")
        #expect(diff.section == CommandsPalettePlugin.section.id)
        #expect(item("new-simulator-tab", in: plugin)?.shortcut == nil)
        #expect(item("reload-page", in: plugin) == nil, "disabled: no browser has focus")
    }

    @Test func theShortcutShownIsTheOneActiveInTheContext() throws {
        let registry = try AppCommandRegistry([
            AppCommand(id: "page", title: "Page", shortcut: CommandShortcut("y"), shortcutScope: .browserFocused) { _ in },
            AppCommand(id: "rest", title: "Rest", shortcut: CommandShortcut("y"), shortcutScope: .notBrowserFocused) { _ in },
        ])
        #expect(item("page", in: plugin(.session, registry: registry))?.shortcut == nil)
        #expect(item("page", in: plugin(.browser, registry: registry))?.shortcut == "⌘Y")
        #expect(item("rest", in: plugin(.session, registry: registry))?.shortcut == "⌘Y")
        #expect(item("rest", in: plugin(.browser, registry: registry))?.shortcut == nil)
    }

    @Test func thePaletteItselfIsNotARow() {
        #expect(item("command-palette", in: plugin(.session)) == nil)
    }

    @Test func theEmptyStateListsTheCommandsToo() {
        let plugin = plugin(.session)
        #expect(plugin.emptyStateItems(in: Self.palette).map(\.id) == plugin.items(in: Self.palette).map(\.id))
        #expect(!plugin.items(in: Self.palette).isEmpty)
    }

    @Test func returnRunsTheCommandOnTheTarget() throws {
        let model = PaletteModel(plugins: [plugin(.session)], context: Self.palette)
        var closed = false
        model.onClose = { closed = true }
        model.query = "show diff"
        #expect(model.selectedRow?.id == "command:show-diff")
        model.handle(.enter)
        #expect(log.entries == ["openDiff"])
        #expect(closed)
    }

    /// #866: New Session opens its page in this palette (navigates) instead of running and opening another palette.
    @Test func aCommandWithAPageOpensItInThePalette() {
        log.pages["new-session"] = PalettePage(id: "new-session", title: "New Session", content: .list([]))
        let model = PaletteModel(plugins: [plugin(.window)], context: Self.palette)
        var closed = false
        model.onClose = { closed = true }
        model.query = "new session"
        #expect(model.selectedRow?.id == "command:new-session")
        model.handle(.enter)
        #expect(model.page?.id == "new-session")
        #expect(log.entries.isEmpty && !closed)
    }

    @Test func aRegisteredPluginCommandIsListed() throws {
        var registry = AppCommandRegistry.builtIn
        try registry.register(AppCommand(id: "plugin-x", title: "Do X", keywords: ["ex"], isEnabled: { $0.hasSession }, run: { _ in }))
        #expect(item("plugin-x", in: plugin(.session, registry: registry))?.keywords == ["ex"])
        #expect(item("plugin-x", in: plugin(.window, registry: registry)) == nil)
    }

    /// #1082: a host that can't run a command (iOS: no Tasks tab, no panels) lists it in the context; it is no row and
    /// its menu item and key command are disabled, whatever its own rule says.
    @Test func aCommandTheHostCantRunIsNeitherListedNorEnabled() throws {
        var context = CommandContext.session
        context.unsupported = ["show-diff", "new-window"]
        let registry = AppCommandRegistry.builtIn
        let diff = try #require(registry.command("show-diff"))
        #expect(!diff.isAvailable(in: context))
        #expect(diff.isAvailable(in: .session))
        #expect(try #require(registry.command("new-window")).isAvailable(in: .session))
        #expect(!(try #require(registry.command("new-window")).isAvailable(in: context)))
        #expect(!(try #require(registry.command("reload-page")).isAvailable(in: .session)), "its own rule still applies")
        let plugin = plugin(context)
        #expect(item("show-diff", in: plugin) == nil)
        #expect(item("new-window", in: plugin) == nil)
        #expect(item("show-files", in: plugin) != nil)
    }

    @Test func aContextSupportsEveryCommandByDefault() {
        #expect(CommandContext().unsupported.isEmpty)
    }
}
