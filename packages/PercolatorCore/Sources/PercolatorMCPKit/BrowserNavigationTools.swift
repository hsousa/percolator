import Foundation
import PercolatorProtocol

/// Moving a tab between pages and capturing it (#318). Navigation goes over the daemon's own ops (`browser.navigate`,
/// `browser.back|forward`, never resent); its end = a new document (no ref state since the mark) with readyState
/// complete, polled every `interval` up to `timeout`. Limits: "new document" = no ref state on this document, so a page that
/// deletes/overwrites `window.__percolatorAgent` before the new document commits can end the wait early with the old URL; a
/// same-document navigation (hash, pushState) creates no new document and waits the full timeout; a failed load (error page) may
/// report the error page's URL or time out (live behaviour unverified).
enum BrowserNavigationTools {
    static let loadTimeout: Duration = .seconds(15)
    static let all: [ToolDefinition] = make(clock: ContinuousClock())

    static func make(
        clock: any Clock<Duration>, timeout: Duration = loadTimeout, interval: Duration = BrowserPageTools.pollInterval
    ) -> [ToolDefinition] {
        [
            navigate(clock: clock, timeout: timeout, interval: interval),
            history(.back, clock: clock, timeout: timeout, interval: interval),
            history(.forward, clock: clock, timeout: timeout, interval: interval),
            screenshot,
        ]
    }

    static func navigate(clock: any Clock<Duration>, timeout: Duration, interval: Duration) -> ToolDefinition {
        ToolDefinition(
            name: "browser_navigate",
            description: """
                Load an http or https address in a browser tab of this Percolator session (replacing its page) and wait \
                until it has loaded (up to 15 s). Old refs are gone afterwards: browser_snapshot again. Not repeated if \
                the connection drops.
                """,
            inputSchema: SimulatorTools.schema([
                "tab": BrowserTools.tabProperty,
                "url": .object(["type": .string("string"), "description": .string("The http or https address to load.")]),
            ], required: ["tab", "url"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["tab", "url"])
            let tab = try BrowserTools.tabID(try args.string("tab"))
            let url = try args.string("url")
            guard !url.allSatisfy(\.isWhitespace), url.utf8.count <= 8192 else { throw ToolError("url must be an http or https address") }
            try await BrowserPage.mark(context, tab: tab)
            try await context.navigateBrowser(tab: tab, url: url)
            return try await loaded(context, tab: tab, verb: "Loaded the page.", clock: clock, timeout: timeout, interval: interval)
        }
    }

    static func history(_ step: BrowserHistoryStep, clock: any Clock<Duration>, timeout: Duration, interval: Duration) -> ToolDefinition {
        let back = step == .back
        return ToolDefinition(
            name: back ? "browser_back" : "browser_forward",
            description: "Go \(back ? "back" : "forward") one page in a browser tab's history and wait until it has loaded. Not repeated if the connection drops.",
            inputSchema: SimulatorTools.schema(["tab": BrowserTools.tabProperty], required: ["tab"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["tab"])
            let tab = try BrowserTools.tabID(try args.string("tab"))
            guard try await context.browserTabs().contains(where: { $0.id == tab }) else {
                throw ToolError("No browser tab \(tab) in this session: browser_list lists them.")
            }
            // `canGoBack`/`canGoForward` are an event-fed cache that can be stale right after a navigation: never a reason to refuse.
            try await BrowserPage.mark(context, tab: tab)
            try await context.browserHistory(tab: tab, step: step)
            let direction = back ? "back" : "forward"
            return try await loaded(
                context, tab: tab, verb: back ? "Went back." : "Went forward.", clock: clock, timeout: timeout, interval: interval,
                unchangedNote: "No new document loaded: the tab may have no page to go \(direction) to (or the step stayed on the same page).")
        }
    }

    /// Polls until a new document has loaded; at the timeout a complete page (no new document: same-page navigation) is
    /// fine, one still loading is an error. Bounded by the poll count and by a deadline on `clock` (slow reads eat into the
    /// timeout instead of stretching it).
    static func loaded<C: Clock<Duration>>(
        _ context: any ToolContext, tab: BrowserTabID, verb: String, clock: C, timeout: Duration, interval: Duration,
        unchangedNote: String = "No new document loaded (a same-page navigation, or none happened)."
    ) async throws -> ToolResult {
        let sleeps = max(1, Int((timeout / interval).rounded(.up)))
        let deadline = clock.now.advanced(by: timeout)
        var last: JSONValue?
        for attempt in 0...sleeps {
            if let state = try await BrowserPage.state(context, tab: tab) {
                last = state
                if state["fresh"]?.boolValue == true, state["ready"]?.stringValue == "complete" {
                    return ToolResult(text: BrowserPage.loadedText(verb, state))
                }
            }
            let left = clock.now.duration(to: deadline)
            if attempt == sleeps || left <= .zero { break }
            try await clock.sleep(for: min(interval, left))
        }
        if let last, last["ready"]?.stringValue == "complete" {
            return ToolResult(text: BrowserPage.loadedText(verb, last, note: unchangedNote))
        }
        let seconds = timeout.components.seconds
        return ToolResult(
            text: "The tab is still loading after \(seconds) s: call browser_wait_for with load to keep waiting, then browser_snapshot.",
            isError: true)
    }

    static let screenshot = ToolDefinition(
        name: "browser_screenshot",
        description: """
            Capture what a browser tab of this Percolator session shows (its viewport) as a PNG image (scaled down when \
            large; a JPEG when the PNG is too big for the browser to send), with a line giving its pixel size. To act on the page, prefer browser_snapshot's refs.
            """,
        inputSchema: SimulatorTools.schema(["tab": BrowserTools.tabProperty], required: ["tab"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["tab"])
        let tab = try BrowserTools.tabID(try args.string("tab"))
        let png = try await context.browserCDP(tab: tab, method: "Page.captureScreenshot", params: .object(["format": .string("png")]), resend: true)
        if let error = png.error, isReplyTooLarge(error) {
            return try await jpegScreenshot(context, tab: tab)
        }
        if let error = png.error {
            throw ToolError("The browser couldn't capture the tab: \(SimulatorFormat.sanitized(error.message, max: 200))")
        }
        guard let base64 = png.result?["data"]?.stringValue, let captured = Data(base64Encoded: base64), SimulatorFormat.pngSize(captured) != nil else {
            throw ToolError("The browser didn't return a PNG image of the tab.")
        }
        let fit = ScreenshotFitter.fit(captured)
        // An image the fitter couldn't shrink (undecodable) must not turn into a line past the limit.
        guard fit.png.count <= ScreenshotFitter.hardLimit else {
            throw ToolError("The screenshot is too large to send, even scaled down: capture a smaller viewport.")
        }
        return ToolResult(text: "Screenshot of \(tab)\(fit.note).", images: [ToolImage(data: fit.png, mimeType: "image/png")])
    }

    /// The host replaces a CDP reply over its cap with this error (`-32000`, "reply too large").
    static func isReplyTooLarge(_ error: BrowserCdpError) -> Bool { error.message.contains("reply too large") }

    /// The one retry when the PNG reply was too large: a JPEG (quality 80) of the same viewport, sent as is when it fits.
    private static func jpegScreenshot(_ context: any ToolContext, tab: BrowserTabID) async throws -> ToolResult {
        let tooLarge = ToolError("The screenshot is too large to capture, even as a JPEG: capture a smaller viewport.")
        let answer = try await context.browserCDP(
            tab: tab, method: "Page.captureScreenshot", params: .object(["format": .string("jpeg"), "quality": .number(80)]), resend: true)
        if let error = answer.error {
            if isReplyTooLarge(error) { throw tooLarge }
            throw ToolError("The browser couldn't capture the tab: \(SimulatorFormat.sanitized(error.message, max: 200))")
        }
        guard let base64 = answer.result?["data"]?.stringValue, let captured = Data(base64Encoded: base64), ScreenshotFitter.isJPEG(captured),
              let size = ScreenshotFitter.imageSize(captured) else {
            throw ToolError("The browser didn't return an image of the tab.")
        }
        guard captured.count <= ScreenshotFitter.maxBytes else { throw tooLarge }
        return ToolResult(
            text: "Screenshot of \(tab) \(size.width)x\(size.height) pixels, sent as a JPEG because the PNG was too large.",
            images: [ToolImage(data: captured, mimeType: "image/jpeg")])
    }
}
