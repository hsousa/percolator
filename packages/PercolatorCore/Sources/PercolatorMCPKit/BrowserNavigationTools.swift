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
    /// The whole tool call, from its start: under the 60 s MCP client tool timeout (Codex ignores cancellation, so a call past it
    /// still navigates while the agent sees a timeout) with `BrowserApprovals.defaultTimeout` (30 s) for the one prompt a call may
    /// hold: the navigate request's own site check. Everything after it (the load polls) gives up at this deadline.
    static let toolDeadline: Duration = .seconds(50)
    static let all: [ToolDefinition] = make(clock: ContinuousClock())

    static func make(
        clock: any Clock<Duration>, timeout: Duration = loadTimeout, interval: Duration = BrowserPageTools.pollInterval,
        deadline: Duration = toolDeadline
    ) -> [ToolDefinition] {
        [
            navigate(clock: clock, timeout: timeout, interval: interval, deadline: deadline),
            history(.back, clock: clock, timeout: timeout, interval: interval, deadline: deadline),
            history(.forward, clock: clock, timeout: timeout, interval: interval, deadline: deadline),
            history(.reload, clock: clock, timeout: timeout, interval: interval, deadline: deadline),
            screenshot,
        ]
    }

    static func navigate(clock: any Clock<Duration>, timeout: Duration, interval: Duration, deadline: Duration = toolDeadline) -> ToolDefinition {
        ToolDefinition(
            name: "browser_navigate",
            description: """
                Load an http or https address in a browser tab of this Percolator session (replacing its page) and wait \
                until it has loaded (up to 15 s). Old refs are gone afterwards: browser_snapshot again. Not repeated if \
                the connection drops. Some sites need the person's answer in Percolator first. A page on a \
                private address (localhost, LAN, tailnet) links and redirects only within that host (else local-network): \
                navigate to the other one. A local HTML file opens with browser_open and its path.
                """,
            inputSchema: SimulatorTools.schema([
                "tab": BrowserTools.tabProperty,
                "url": .object(["type": .string("string"), "description": .string("The http or https address to load.")]),
            ], required: ["tab", "url"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["tab", "url"])
            let tab = try await BrowserTools.tabID(try args.string("tab"), context: context)
            let url = try args.string("url")
            guard !url.allSatisfy(\.isWhitespace), url.utf8.count <= 8192 else { throw ToolError("url must be an http or https address") }
            let step = Step(
                verb: "Loaded the page.", unchangedNote: "No new document loaded (a same-page navigation, or none happened).",
                oldURL: { try await context.browserTabs().first { $0.id == tab }?.url },
                send: { try await context.navigateBrowser(tab: tab, url: url) })
            return try await run(context, tab: tab, step: step, clock: clock, timeout: timeout, interval: interval, deadline: deadline)
        }
    }

    static func history(
        _ step: BrowserHistoryStep, clock: any Clock<Duration>, timeout: Duration, interval: Duration, deadline: Duration = toolDeadline
    ) -> ToolDefinition {
        let wording = HistoryWording(step)
        return ToolDefinition(
            name: wording.name,
            description: wording.description,
            inputSchema: SimulatorTools.schema(["tab": BrowserTools.tabProperty], required: ["tab"])
        ) { arguments, context in
            let args = try Arguments(arguments, allowed: ["tab"])
            let tab = try await BrowserTools.tabID(try args.string("tab"), context: context)
            // `canGoBack`/`canGoForward` are an event-fed cache that can be stale right after a navigation: never a reason to refuse.
            let navigation = Step(
                verb: wording.verb,
                unchangedNote: wording.unchangedNote,
                oldURL: { try await context.browserTabs().first { $0.id == tab }?.url },
                send: { try await context.browserHistory(tab: tab, step: step) })
            return try await run(context, tab: tab, step: navigation, clock: clock, timeout: timeout, interval: interval, deadline: deadline)
        }
    }

    /// A history tool's name and wording.
    struct HistoryWording {
        let name: String, description: String, verb: String, unchangedNote: String

        init(_ step: BrowserHistoryStep) {
            switch step {
            case .back, .forward:
                let direction = step == .back ? "back" : "forward"
                name = "browser_\(direction)"
                description = "Go \(direction) one page in a browser tab's history and wait until it has loaded. Not repeated if the connection drops."
                verb = step == .back ? "Went back." : "Went forward."
                unchangedNote = "No new document loaded: the tab may have no page to go \(direction) to (or the step stayed on the same page)."
            case .reload:
                // #666: an agent that changed a page it shows reloads that tab; opening a new address and closing the old tab
                // moves the page out of the region the person put it in.
                name = "browser_reload"
                description = """
                    Reload a browser tab's page (after you changed what it shows, e.g. a mock you are editing) and wait until \
                    it has loaded. Use it instead of opening a new address and closing the old tab: the tab stays where the \
                    person put it. Not repeated if the connection drops. A local HTML file opens with browser_open and its \
                    path.
                    """
                verb = "Reloaded the page."
                unchangedNote = "No new document loaded: the reload may not have happened."
            }
        }
    }

    /// One navigation tool's own part of `run`: its wording, the tab's address before it, and the wire op.
    struct Step: Sendable {
        let verb: String
        let unchangedNote: String
        let oldURL: @Sendable () async throws -> String?
        let send: @Sendable () async throws -> Void
    }

    /// One navigation: mark the current page, `send` the wire op, wait for the new document, all inside `deadline` from now.
    /// The mark is a cdp on the CURRENT page, which the daemon gates on that page's site: a gate refusal there (denied,
    /// approval needed, too many prompts) must neither fail the call nor ask about the old site, so it means "no mark"; the new
    /// document is then told apart by an address that changed from `oldURL` (a same-address reload waits out the timeout). The
    /// `send` request itself is gated on the target. A tool call holds at most that one prompt.
    static func run<C: Clock<Duration>>(
        _ context: any ToolContext, tab: BrowserTabID, step: Step, clock: C, timeout: Duration, interval: Duration, deadline: Duration
    ) async throws -> ToolResult {
        let limit = clock.now.advanced(by: deadline)
        // The whole call races one watcher on `limit`: whatever is running (a prompt wait in `send`, a slow read) is cancelled
        // when it fires, and the call ends with `deadlineLine`. The body wins otherwise and the watcher is cancelled.
        return try await withThrowingTaskGroup(of: ToolResult.self) { group in
            group.addTask {
                var unmarkedURL: String??
                do {
                    try await BrowserPage.mark(context, tab: tab)
                } catch let error as ToolError where error.gate != nil {
                    unmarkedURL = .some(try? await step.oldURL())
                }
                try await step.send()
                return try await loaded(
                    context, tab: tab, verb: step.verb, clock: clock, timeout: timeout, interval: interval, unchangedNote: step.unchangedNote,
                    limit: limit, unmarked: unmarkedURL)
            }
            group.addTask {
                let left = clock.now.duration(to: limit)
                if left > .zero { try await clock.sleep(for: left) }
                return ToolResult(text: deadlineLine)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// What the agent reads when a site gate refusal reached the load polls: the page moved to a site the person has not allowed.
    static func redirectLine(_ gate: ToolError.SiteGate) -> String {
        switch gate {
        case .approvalRequired(let site?):
            "The page redirected to \(BrowserPage.safeLine(site)); approve it in Percolator, then call browser_snapshot."
        case .denied(let site?):
            "The page redirected to \(BrowserPage.safeLine(site)), which is blocked for this project; ask the user to allow it in Percolator, then call browser_snapshot."
        case .approvalRequired(nil), .denied(nil):
            "The page redirected to a site that needs approval; approve it in Percolator, then call browser_snapshot."
        case .tooManyPending:
            "The page redirected to a site that needs approval, and too many approvals are pending; answer or dismiss them in Percolator, then call browser_snapshot."
        }
    }

    static let deadlineLine = "Stopped waiting before the page finished loading. If it redirected to a site that needs approval, approve it in Percolator, then call browser_snapshot."

    /// Polls until a new document has loaded; at the timeout a complete page (no new document: same-page navigation) is
    /// fine, one still loading is an error. Bounded by the poll count and by a deadline on `clock` (slow reads eat into the
    /// timeout instead of stretching it), and by `limit` (the whole tool call; `run` cancels whatever still runs then and ends the call with
    /// `deadlineLine`); a read the daemon's site gate refuses (a redirect to a site not allowed) ends it with
    /// `redirectLine`, never an error and never the old page. `unmarked` (the old address, nil = unknown) = no mark was made:
    /// only a changed address counts as a new document.
    static func loaded<C: Clock<Duration>>(
        _ context: any ToolContext, tab: BrowserTabID, verb: String, clock: C, timeout: Duration, interval: Duration,
        unchangedNote: String = "No new document loaded (a same-page navigation, or none happened).",
        limit: C.Instant? = nil, unmarked: String?? = nil
    ) async throws -> ToolResult {
        let sleeps = max(1, Int((timeout / interval).rounded(.up)))
        let limit = limit ?? clock.now.advanced(by: timeout)
        let deadline = min(clock.now.advanced(by: timeout), limit)
        var last: JSONValue?
        for attempt in 0...sleeps {
            let state: JSONValue?
            do {
                state = try await BrowserPage.state(context, tab: tab)
            } catch let error as ToolError {
                if let gate = error.gate { return ToolResult(text: redirectLine(gate)) }
                throw error
            }
            if let state {
                last = state
                let changed = unmarked.map { old in old == nil || state["url"]?.stringValue != old } ?? true
                if state["fresh"]?.boolValue == true, changed, state["ready"]?.stringValue == "complete" {
                    return ToolResult(text: BrowserPage.loadedText(verb, state))
                }
            }
            let left = clock.now.duration(to: deadline)
            if attempt == sleeps || left <= .zero { break }
            try await clock.sleep(for: min(interval, left))
        }
        if limit <= clock.now { return ToolResult(text: deadlineLine) }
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
            Capture what a browser tab of this Percolator session shows (its viewport; the whole page with full_page true) as \
            a PNG image (scaled down when large; a JPEG when the PNG is too big for the browser to send), with a line giving \
            its pixel size. To act on the page, prefer browser_snapshot's refs. Pages are captured here only: never another \
            browser engine (headless Chrome, Safari) or screencapture.
            """,
        inputSchema: SimulatorTools.schema([
            "tab": BrowserTools.tabProperty,
            "full_page": .object([
                "type": .string("boolean"),
                "description": .string("Capture the whole page, beyond the viewport (default false: what the tab shows)."),
            ]),
        ], required: ["tab"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["tab", "full_page"])
        let fullPage = try args.optionalBool("full_page") ?? false
        let tab = try await BrowserTools.tabID(try args.string("tab"), context: context)
        let capture = fullPage ? try await fullPageCapture(context, tab: tab) : Capture.viewport
        let png = try await context.browserCDP(tab: tab, method: "Page.captureScreenshot", params: capture.params(["format": .string("png")]), resend: true)
        try await BrowserPage.refuseOffSite(png.error, context: context, tab: tab)
        if let error = png.error, isReplyTooLarge(error) {
            return try await jpegScreenshot(context, tab: tab, capture: capture)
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
            throw ToolError("The screenshot is too large to send, even scaled down: \(capture.smaller).")
        }
        return ToolResult(text: "\(capture.title) of \(tab)\(fit.note)\(capture.cutNote).", images: [ToolImage(data: fit.png, mimeType: "image/png")])
    }

    /// Longest side of a full-page capture in device pixels (#1164; Chromium's surface limit): a runaway page is cut there
    /// (top left), and says so. A Retina tab renders each CSS pixel `scale` times: the CSS cut is this over the scale.
    static let maxFullPageLength = 16384

    /// What a `Page.captureScreenshot` covers: the viewport, or the page's content clipped to `maxFullPageLength`.
    struct Capture: Sendable {
        /// The page's whole content size (CSS pixels), nil for the viewport.
        let page: (width: Double, height: Double)?
        /// Device pixels per CSS pixel, 1...4.
        var scale: Double = 1

        static let viewport = Capture(page: nil)

        var clip: (width: Double, height: Double)? {
            let side = (Double(maxFullPageLength) / scale).rounded(.down)
            return page.map { (min($0.width, side), min($0.height, side)) }
        }

        func params(_ base: [String: JSONValue]) -> JSONValue {
            guard let clip else { return .object(base) }
            return .object(base.merging([
                "captureBeyondViewport": .bool(true),
                "clip": .object(["x": .number(0), "y": .number(0), "width": .number(clip.width), "height": .number(clip.height), "scale": .number(1)]),
            ]) { $1 })
        }

        var title: String { page == nil ? "Screenshot" : "Full-page screenshot" }
        var smaller: String { page == nil ? "capture a smaller viewport" : "capture the viewport (full_page false) instead" }

        var cutNote: String {
            guard let page, let clip, clip != page else { return "" }
            let size = { (width: Double, height: Double) in "\(Int(width.rounded(.up)))x\(Int(height.rounded(.up)))" }
            return "; the page is \(size(page.width, page.height)) CSS pixels, only its top left \(size(clip.width, clip.height)) is shown"
        }
    }

    /// The page's content size from `Page.getLayoutMetrics` (`cssContentSize`), as a full-page capture.
    private static func fullPageCapture(_ context: any ToolContext, tab: BrowserTabID) async throws -> Capture {
        let answer = try await context.browserCDP(tab: tab, method: "Page.getLayoutMetrics", params: nil, resend: true)
        try await BrowserPage.refuseOffSite(answer.error, context: context, tab: tab)
        let metrics = answer.result
        let size = metrics?["cssContentSize"]
        guard answer.error == nil, let width = size?["width"]?.doubleValue, let height = size?["height"]?.doubleValue,
              width.isFinite, height.isFinite, width >= 1, height >= 1 else {
            throw ToolError("The browser didn't report the page's size: capture the viewport (full_page false) instead.")
        }
        // Device over CSS layout viewport width; unknown or nonsense = 1.
        let device = metrics?["layoutViewport"]?["clientWidth"]?.doubleValue ?? 0
        let css = metrics?["cssLayoutViewport"]?["clientWidth"]?.doubleValue ?? 0
        let ratio = device / css
        let scale = ratio.isFinite && ratio >= 1 ? min(ratio, 4) : 1
        return Capture(page: (width, height), scale: scale)
    }

    /// The host replaces a CDP reply over its cap with this error (`-32000`, "reply too large").
    static func isReplyTooLarge(_ error: BrowserCdpError) -> Bool { error.message.contains("reply too large") }

    /// The one retry when the PNG reply was too large: a JPEG (quality 80) of the same capture, sent as is when it fits.
    private static func jpegScreenshot(_ context: any ToolContext, tab: BrowserTabID, capture: Capture) async throws -> ToolResult {
        let tooLarge = ToolError("The screenshot is too large to capture, even as a JPEG: \(capture.smaller).")
        let answer = try await context.browserCDP(
            tab: tab, method: "Page.captureScreenshot", params: capture.params(["format": .string("jpeg"), "quality": .number(80)]), resend: true)
        try await BrowserPage.refuseOffSite(answer.error, context: context, tab: tab)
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
            text: "\(capture.title) of \(tab) \(size.width)x\(size.height) pixels, sent as a JPEG because the PNG was too large\(capture.cutNote).",
            images: [ToolImage(data: captured, mimeType: "image/jpeg")])
    }
}
