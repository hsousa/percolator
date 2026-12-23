import SwiftUI

/// Maximum content widths per surface, from the design system: a capped column centers in a wider pane.
/// Fill surfaces (diff, terminals, editor tabs) take the whole pane and don't use `contentColumn`.
public enum ContentWidth {
    /// The conversation column: transcript rows (their horizontal padding inside), composer, status bar, todo strip,
    /// pending requests, limit banner, start error.
    public static let conversation: CGFloat = {
        #if DEBUG
        // UI tests narrow the column (`-PercolatorContentWidth <pt>`) so the cap shows in a window the screen can host.
        let override = UserDefaults.standard.double(forKey: "PercolatorContentWidth")
        if override >= 200 { return CGFloat(override) }
        #endif
        return 760
    }()
    /// Agent prose inside a transcript row, leading-aligned (code, tables, tool lines and diffs keep the full row), at
    /// the design body size: `TranscriptType.proseWidth` scales it.
    public static let prose: CGFloat = 730
    /// A centered state panel (an icon, a title, a line or two and a button).
    public static let statePanel: CGFloat = 420
    /// A clicked transcript link's preview card (`LinkPreviewCard`).
    public static let linkPreviewCard: CGFloat = 320
    /// The composer's slash-command popover (`SlashCommandPopover`), at most; narrower in a narrow pane.
    public static let slashPopover: CGFloat = 360
    /// The simulator controls panel as a sheet over the picture (narrow tab), at most.
    public static let simulatorControlsSheet: CGFloat = 360
    /// The simulator controls panel docked beside the picture (wide tab).
    public static let simulatorControlsDocked: CGFloat = 300
    /// The simulator device picker popover.
    public static let simulatorPicker: CGFloat = 300
    /// The Save a Copy sheet of a read-only file (#1175): a folder list and a name field.
    public static let saveCopySheet: CGFloat = 460
    /// The build queue popover's list (`BuildQueuePopover`, #1378); a row's detail adds its own width beside it.
    public static let buildQueueList: CGFloat = 320
    /// A queue row's job detail (`SlotJobPopover`, #746): the job window's layout at a little over its minimum width.
    public static let slotJobPopover: CGFloat = 600
    /// A queue row's simulator detail (`SlotSimulatorPopover`, #1308).
    public static let slotSimulatorPopover: CGFloat = 360
    /// The command palette panel (⌘K), at most; narrower over a narrow window.
    public static let palette: CGFloat = 640
    /// A job window's events column (`SlotJobDetailView`).
    public static let slotJobEvents: CGFloat = 240
    /// A browser tab's Dev Servers popover, minimum (`BrowserServersPopover`).
    public static let serversPopover: CGFloat = 220
}

extension View {
    /// Caps the view at `width` and centers that column in whatever width it is offered.
    /// `alignment` places the content inside the column when it is narrower than it.
    public func contentColumn(_ width: CGFloat = ContentWidth.conversation, alignment: Alignment = .center) -> some View {
        frame(maxWidth: width, alignment: alignment).frame(maxWidth: .infinity)
    }
}
