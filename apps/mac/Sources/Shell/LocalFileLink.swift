import AppKit
import PercolatorUI

/// A clicked `file:` link the transcript rules refuse, on This Mac (#521, ADR 0007): the Open in Default App rule
/// (`DefaultAppPolicy`: aliases and symlinks resolved, plain documents only), then an ask showing the resolved path, then
/// checked again (the file may have been swapped while the ask was up) and the resolved file opened. Anything else is
/// `refuse`d (the window's alert), never handed to the system. `check`, `confirm`, `appName`, `open` are tests' seams.
@MainActor
struct LocalFileLink {
    var check: @MainActor (URL) async -> URL? = { await DefaultAppPolicy.check($0) }
    var confirm: @MainActor (LinkAskPrompt) async -> Bool = { await LinkAsk.confirm($0) }
    var appName: @MainActor (URL) -> String? = { LinkAsk.appName(toOpen: $0) }
    var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    func open(_ url: URL, refuse: @MainActor (String) -> Void) async {
        guard url.isFileURL, let target = await check(url) else {
            refuse(LinkAskPrompt.refusedFile(url))
            return
        }
        guard await confirm(.file(target, app: appName(target))) else { return }
        guard await check(target) == target else {
            refuse(LinkAskPrompt.refusedFile(target))
            return
        }
        open(target)
    }
}
