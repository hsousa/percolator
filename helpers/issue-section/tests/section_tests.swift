// The issue section's scripts (ADR 0073, 0074) against saved GitHub pages, in an isolated world of a WebKit page at a
// github.com address (nothing is loaded from there). Run by scripts/browser-host/test.sh. Real clicks: drive_host.py.
// Usage: section_tests <helpers/issue-section>
import AppKit
import WebKit

@MainActor final class Page: NSObject, WKNavigationDelegate {
    static let issue = "https://github.com/Acme/widgets/issues/42"
    static let panel = "https://github.com/orgs/acme/projects/3/views/1?pane=issue&issue=Acme%7Cwidgets%7C42"
    static let world = WKContentWorld.world(name: "percolator-section")
    let view: WKWebView
    private var loaded: CheckedContinuation<Void, Never>?

    /// `loaded`: GitHub's app says it is done, which the section waits for.
    init(_ file: String, at address: String, width: CGFloat = 1100, loaded isLoaded: Bool = true, edit: (String) -> String = { $0 }) async throws {
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 800))
        super.init()
        view.navigationDelegate = self
        let html = edit(try String(contentsOf: root.appending(path: "tests/pages/\(file).html"), encoding: .utf8))
        await withCheckedContinuation { loaded = $0; view.loadHTMLString(html, baseURL: URL(string: address)) }
        // Tests read what is drawn in the closed roots; `acts` and `asks` are what the scripts told the connection.
        try await run("""
        globalThis.roots = new Map(); globalThis.asks = []; globalThis.acts = [];
        const attach = Element.prototype.attachShadow;
        Element.prototype.attachShadow = function (options) { const r = attach.call(this, options); roots.set(this, [r, options.mode]); return r; };
        """)
        for script in ["github", "section"] { try await run(try String(contentsOf: root.appending(path: "\(script).js"), encoding: .utf8)) }
        try await run("""
        globalThis.section = percolatorSection(percolatorSites.github, { ask: (i) => asks.push(i), act: (a) => acts.push(a) });
        globalThis.sized = 0; new ResizeObserver(() => { sized = innerWidth; }).observe(document.documentElement);
        globalThis.hosts = (role) => [...document.querySelectorAll(`[role=${role}][aria-label=Percolator]`)];
        globalThis.settle = () => new Promise((done) => setTimeout(done, 30));
        globalThis.show = async (session, issue = 'acme/widgets#42') => { section.update({ issue, session }); await settle(); };
        """)
        if isLoaded { try await run("document.querySelector('react-app').classList.add('loaded'); await settle();") }
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) { loaded?.resume(); loaded = nil }

    @discardableResult func run(_ body: String, page: Bool = false) async throws -> Any? {
        try await view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: page ? .page : Self.world)
    }

    func text(_ body: String) async throws -> String { try await run("return String(\(body))") as? String ?? "nil" }

    func resize(_ width: CGFloat) async throws {
        view.setFrameSize(NSSize(width: width, height: 800))
        // `sized` observes after the script does, so it has the width once the script was told.
        for _ in 0..<500 where try await text("sized") != "\(Int(width))" { try await Task.sleep(for: .milliseconds(10)) }
        try await run("await settle();")
    }
}

var checks = 0
var failures = 0
@MainActor func expect(_ page: Page, _ body: String, _ wanted: String, _ what: String, line: Int = #line) async throws {
    checks += 1
    let got = try await page.text(body)
    guard got != wanted else { return }
    failures += 1
    print("FAIL section_tests.swift:\(line): \(what): got \(got), wanted \(wanted)")
}

let root = URL(filePath: CommandLine.arguments[1])
let named = "{ name: 'Reorder rows', status: 'Working', detail: 'ptr-04', outcome: 'Done: ready', more: '2 more sessions' }"
let edit = #"<button data-component="IconButton">E</button><span data-component="Tooltip">Edit issue title</span>"#
let placed = "hosts('region').map((h) => h.parentElement.dataset.testid + '>' + h.nextElementSibling.className).join()"
let words = "hosts('region').map((h) => [...roots.get(h)[0].querySelectorAll('.s > *')].map((e) => e.textContent).join('|')).join()"
let icons = "hosts('group').filter((h) => h.checkVisibility()).map((h) => roots.get(h)[0].querySelector('button').title + (roots.get(h)[0].querySelector('i') ? '*' : '')).join()"

@MainActor func suite() async throws {
    for (file, address) in [("issue", Page.issue), ("project", Page.panel)] {
        let page = try await Page(file, at: address)
        try await expect(page, "asks.join()", "acme/widgets#42", "\(file): asks for the address's issue once")
        try await expect(page, "hosts('region').length", "0", "\(file): nothing drawn, no space kept, before the answer")
        try await page.run("await show(undefined)")
        try await expect(page, placed, "sticky-sidebar>blocks", "\(file): at the top of the sidebar, inside its sticky part")
        try await expect(page, words, "Percolator|Start Session", "\(file): without a session")
        try await page.run("await show(\(named))")
        try await expect(page, words, "Percolator|Reorder rows|Working · ptr-04|Done: ready|2 more sessions|Show Session", "\(file): with one")
        try await expect(page, "[...roots.values()].every((r) => r[1] === 'closed')", "true", "\(file): closed roots")
        try await expect(page, icons, "", "\(file): no icon beside a sidebar")
        // GitHub redraws: put back once, never twice.
        try await page.run("hosts('region')[0].remove(); await settle();")
        try await expect(page, placed, "sticky-sidebar>blocks", "\(file): back after a redraw")
        try await page.run("const p = document.querySelector('[data-testid=sticky-sidebar]'); const c = p.cloneNode(true); c.querySelector('[role=region]').remove(); p.replaceWith(c); await settle();")
        try await expect(page, placed, "sticky-sidebar>blocks", "\(file): in the rebuilt sidebar")
        // Resizing both ways: GitHub's own layout shows one icon of each header.
        try await page.resize(700)
        try await expect(page, icons, "Show Session: Reorder rows*,Show Session: Reorder rows*", "\(file): icons while the sidebar is below")
        try await expect(page, "hosts('group').every((h) => { const r = roots.get(h)[0].querySelector('svg').getBoundingClientRect(); const p = roots.get(h)[0].querySelector('path').getBoundingClientRect(); return !h.checkVisibility() || (r.width === 16 && p.width > 9 && p.left >= r.left && p.right <= r.right && p.top >= r.top && p.bottom <= r.bottom && roots.get(h)[0].querySelectorAll('circle').length === 3); })",
                         "true", "\(file): the logo, whole and inside its 16 points")
        try await page.run("await show(undefined)")
        try await expect(page, icons, "Start Session,Start Session", "\(file): icons without a session")
        try await page.resize(400)
        try await expect(page, "hosts('group').filter((h) => h.checkVisibility() && h.closest('[data-testid=issue-metadata-sticky]')).length",
                         file == "project" ? "0" : "1", "\(file): the sticky header under 430 points")
        // GitHub rebuilds the sidebar while something changes: what comes back is the newest, not what was drawn last there.
        try await page.run("globalThis.pane = document.querySelector('[data-testid=sticky-sidebar]'); globalThis.paneHome = pane.parentElement; pane.remove(); await settle(); await show(\(named)); paneHome.append(pane); await settle();")
        try await expect(page, words, "Percolator|Reorder rows|Working · ptr-04|Done: ready|2 more sessions|Show Session", "\(file): changed while the sidebar was gone")
        try await page.run("await show(undefined)")
        try await page.resize(1100)
        try await expect(page, "hosts('group').length", "0", "\(file): icons go when it is wide again")
        // Clicks the page makes are not even reported.
        try await page.run("for (const [h, [r]] of roots) { h.click(); r.querySelector('button').click(); r.querySelector('button').dispatchEvent(new MouseEvent('click')); }")
        try await expect(page, "acts.length", "0", "\(file): a script's click")
        // The tab's own session: what it does, nothing to show.
        try await page.run("await show({ name: 'Mine', status: 'Idle', own: true })")
        try await expect(page, words, "Percolator|Mine|Idle", "\(file): the tab's own session has no button")
        try await page.resize(700)
        try await expect(page, "hosts('group').length", "0", "\(file): nor an icon")
        try await page.run("section.update(null); await settle();")
        try await expect(page, "hosts('region').length + hosts('group').length", "0", "\(file): turned off")
    }

    let signedIn = try await Page("issue", at: Page.issue) { $0.replacingOccurrences(of: "<!--EDIT-->", with: edit) }
    try await signedIn.run("await show(undefined)")
    try await expect(signedIn, "document.querySelector('h1').textContent.endsWith('#42EEdit issue title')", "true", "the title signed in")
    try await expect(signedIn, words, "Percolator|Start Session", "a title with its Edit button")
    let inline = try await Page("issue", at: Page.issue) { $0.replacingOccurrences(of: "<span class=\"number\">#42</span>", with: "#42" + edit) }
    try await inline.run("await show(undefined)")
    try await expect(inline, words, "Percolator|Start Session", "a number without an element of its own")

    // Moving between issues: the address first, the title later.
    let moving = try await Page("project", at: Page.panel)
    try await moving.run("await show(\(named))")
    try await moving.run("history.pushState(null, '', '?pane=issue&issue=Acme%7Cwidgets%7C43'); document.body.append(document.createElement('i')); await settle();")
    try await expect(moving, "asks.join()", "acme/widgets#42,acme/widgets#43", "asks as soon as the address changes")
    try await expect(moving, "hosts('region').length", "0", "never the last issue's session")
    try await moving.run("await show(undefined, 'acme/widgets#43')")
    try await expect(moving, "hosts('region').length", "0", "not over the old issue's text")
    try await moving.run("for (const e of document.querySelectorAll('.number')) e.textContent = '#43'; await settle();")
    try await expect(moving, words, "Percolator|Start Session", "once the title follows")
    try await moving.run("await show(\(named))")
    try await expect(moving, "hosts('region').length", "0", "a late answer about another issue")
    try await moving.run("history.pushState(null, '', '?'); document.querySelector('[role=dialog]').remove(); await settle();")
    try await expect(moving, "String(asks.at(-1)) + hosts('region').length", "null0", "the panel closed")

    let early = try await Page("issue", at: Page.issue, loaded: false)
    try await early.run("await show(undefined)")
    try await expect(early, "asks.length + hosts('region').length", "0", "waits for GitHub's app")
    try await early.run("document.querySelector('react-app').classList.add('loaded'); await settle();")
    try await expect(early, words, "Percolator|Start Session", "starts once it is loaded")

    let unknown = try await Page("issue", at: Page.issue) { $0.replacingOccurrences(of: "issue-viewer-metadata-pane", with: "renamed") }
    let before = try await unknown.text("document.body.innerHTML")
    try await unknown.run("await show(\(named))")
    try await expect(unknown, "document.body.innerHTML", before, "a page without the position is untouched")

    let hostile = try await Page("issue", at: Page.issue)
    try await hostile.run("await show({ name: '<img src=x>', status: 'Working' })")
    try await expect(hostile, "roots.get(hosts('region')[0])[0].querySelectorAll('img').length", "0", "a name is text")
    try await expect(hostile, "document.body.innerText.includes('Working')", "false", "the page's text doesn't hold it")
    _ = try await hostile.run("new MutationObserver(() => document.querySelectorAll('[aria-label=Percolator]').forEach((e) => e.remove())).observe(document, { childList: true, subtree: true })", page: true)
    try await hostile.run("hosts('region')[0].remove(); await settle(); await settle(); await show(undefined);")
    try await expect(hostile, "hosts('region').length", "0", "gives up on a page that keeps removing it")

    // Only an extension's sections say these (ADR 0076).
    let outside = try await Page("issue", at: Page.issue)
    try await outside.run("section.update({ issue: 'acme/widgets#42', closed: true }); await settle();")
    try await expect(outside, words, "Percolator|Open in Percolator", "the app is closed")
    try await outside.resize(700)
    try await expect(outside, icons, "Open in Percolator,Open in Percolator", "icons while the app is closed")
    try await outside.resize(1100)
    try await outside.run("section.update({ issue: 'acme/widgets#42', notice: '<b>Update</b>' }); await settle();")
    try await expect(outside, words, "Percolator|Start Session|<b>Update</b>", "a notice is text, after the button")

    let themed = try await Page("issue", at: Page.issue)
    try await themed.run("await show(\(named))")
    let colour = "getComputedStyle(roots.get(hosts('region')[0])[0].querySelector('.n')).color"
    try await expect(themed, colour, "rgb(31, 35, 40)", "light")
    try await themed.run("document.documentElement.dataset.colorMode = 'dark'")
    try await expect(themed, colour, "rgb(240, 246, 252)", "dark")

    for (address, key) in [("https://github.com/Acme/widgets/issues", "null"), ("https://github.com/Acme/widgets/pull/42", "null"),
                           ("https://github.com/users/me/projects/3?pane=issue&issue=a%7Cb%7C5", "a/b#5"),
                           ("https://github.com/users/me/projects/3?pane=info", "null")] {
        try await expect(try await Page("issue", at: address), "percolatorSites.github.issue()", key, address)
    }
}

Task { @MainActor in
    do { try await suite() } catch { failures += 1; print("FAIL section_tests: \(error)") }
    print("section: \(checks) checks, \(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL section_tests: timed out"); exit(1) }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
