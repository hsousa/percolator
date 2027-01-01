// The Safari extension's scripts (ADR 0077) together: its background.js and the Chromium extension's content.js over
// helpers/issue-section's, in a WebKit page at a github.com address (nothing is loaded from there), with a stand-in for `chrome`
// and the app's extension behind it. Run by scripts/browser-host/test.sh.
// Usage: extension_tests <helpers>
import AppKit
import WebKit

let helpers = URL(filePath: CommandLine.arguments[1])

@MainActor final class Page: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
    private(set) var opened: [String] = []
    private var loaded: CheckedContinuation<Void, Never>?

    /// Waits are 1/20 as long; `waits` has the ones asked for.
    static let fake = """
    globalThis.waits = []; globalThis.requests = []; globalThis.broken = false;
    const wait = setTimeout.bind(globalThis);
    globalThis.setTimeout = (f, ms) => { waits.push(ms); return wait(f, ms / 20); };
    globalThis.settle = () => new Promise((done) => wait(done, 40));
    const event = () => { const all = []; return { all, addListener: (f) => all.push(f), fire: (...a) => all.forEach((f) => f(...a)) }; };
    const ports = () => {
      const made = [0, 1].map(() => ({ onMessage: event(), onDisconnect: event() }));
      made.forEach((port, i) => {
        const other = made[1 - i]; port.open = true;
        port.postMessage = (m) => { if (!port.open) throw new Error('disconnected'); const copy = JSON.parse(JSON.stringify(m)); queueMicrotask(() => other.onMessage.fire(copy)); };
        port.disconnect = () => { if (!port.open) return; port.open = other.open = false; queueMicrotask(() => other.onDisconnect.fire()); };
      });
      return made;
    };
    const onConnect = event();
    globalThis.chrome = { runtime: {
      onConnect, getManifest: () => ({ version: '27.1' }),
      connect: () => { const [tab, worker] = ports(); queueMicrotask(() => onConnect.fire(worker)); globalThis.tabPort = tab; return tab; },
      sendNativeMessage: (name, message) => new Promise((done, fail) => { requests.push({ message: JSON.parse(JSON.stringify(message)), done, fail }); if (broken) fail(new Error('ended')); }),
    } };
    globalThis.last = () => requests.at(-1);
    globalThis.asks = () => JSON.stringify(last().message.asks);
    globalThis.reply = async (answer) => { last().done(answer); await settle(); };
    globalThis.answer = (state, link, id) => reply({ answers: [{ id: id ?? last().message.asks.at(-1).id, state, link }] });
    globalThis.roots = new Map();
    const attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (options) { const r = attach.call(this, options); roots.set(this, r); return r; };
    globalThis.words = () => [...document.querySelectorAll('[role=region][aria-label=Percolator]')].map((h) => [...roots.get(h).querySelectorAll('.s > *')].map((e) => e.textContent).join('|')).join();
    """

    init(at address: String = "https://github.com/Acme/widgets/issues/42") async throws {
        super.init()
        view.navigationDelegate = self
        let html = try String(contentsOf: helpers.appending(path: "issue-section/tests/pages/issue.html"), encoding: .utf8)
        await withCheckedContinuation { loaded = $0; view.loadHTMLString(html, baseURL: URL(string: address)) }
        try await run(Self.fake)
        for script in ["issue-section/github.js", "issue-section/section.js"] { try await load(script) }
        // `act` is what the section calls after a person's click, which its own tests cover.
        try await run("const real = percolatorSection; globalThis.percolatorSection = (site, c) => { globalThis.act = (issue) => c.act({ issue }); return real(site, c); };")
        try await load("safari-extension/background.js")
        try await load("chromium-extension/content.js")
        try await run("document.querySelector('react-app').classList.add('loaded'); await settle(); await settle();")
    }

    private func load(_ script: String) async throws {
        try await run(try String(contentsOf: helpers.appending(path: script), encoding: .utf8))
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) { loaded?.resume(); loaded = nil }

    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.scheme?.hasPrefix("http") == false, url.scheme != "about" else { return .allow }
        opened.append(url.absoluteString)
        return .cancel
    }

    @discardableResult func run(_ body: String) async throws -> Any? {
        try await view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    func text(_ body: String) async throws -> String { try await run("return String(\(body))") as? String ?? "nil" }
}

var checks = 0
var failures = 0
@MainActor func expect(_ got: String, _ wanted: String, _ what: String, line: Int = #line) {
    checks += 1
    guard got != wanted else { return }
    failures += 1
    print("FAIL extension_tests.swift:\(line): \(what): got \(got), wanted \(wanted)")
}

let state = "{ issue: 'acme/widgets#42', session: { name: 'Reorder rows', status: 'Working' } }"
let shown = "Percolator|Reorder rows|Working|Show Session"

@MainActor func suite() async throws {
    let page = try await Page()
    expect(try await page.text("asks() + last().message.version"), #"[{"id":1,"url":"https://github.com/acme/widgets/issues/42","state":null,"link":null}]27.1"#, "the tab's issue, nothing known")
    expect(try await page.text("words()"), "", "nothing before the answer")
    try await page.run("await answer(\(state), 'percolator://session?id=mac:s')")
    expect(try await page.text("words()"), shown, "the session")
    expect(try await page.text("requests.length + last().message.asks[0].state.session.name + last().message.asks[0].link"), "2Reorder rowspercolator://session?id=mac:s", "asks on, saying what it knows")
    try await page.run("act('acme/widgets#42'); await settle();")
    expect(page.opened.joined(separator: " "), "percolator://session?id=mac:s", "a click opens the app")

    // No news: asked again, nothing redrawn or lost.
    try await page.run("await reply({ answers: [] })")
    expect(try await page.text("requests.length + words()"), "3" + shown, "asks again after a quiet wait")
    try await page.run("await answer({ issue: 'acme/widgets#42', closed: true }, 'percolator://issue?url=x')")
    expect(try await page.text("words()"), "Percolator|Open in Percolator", "the app was closed")

    // A second tab: both are asked about in one request, and the older request no longer counts.
    try await page.run("globalThis.older = last(); globalThis.other = chrome.runtime.connect(); other.got = []; other.onMessage.addListener((m) => other.got.push(m)); await settle(); other.postMessage({ url: 'https://github.com/acme/widgets/issues/7' }); await settle();")
    expect(try await page.text("last().message.asks.map((a) => a.id).join()"), "1,2", "both tabs")
    expect(try await page.text("last().message.client === requests[0].message.client"), "true", "the same scripts")
    let before = try await page.text("requests.length")
    try await page.run("older.done({ answers: [{ id: 1, state: \(state), link: null }] }); await settle();")
    expect(try await page.text("requests.length + words()"), before + "Percolator|Open in Percolator", "a replaced request changes nothing and asks nothing")
    try await page.run("await answer({ issue: 'acme/widgets#7' }, null, 2)")
    expect(try await page.text("JSON.stringify(other.got)"), #"[{"state":{"issue":"acme/widgets#7"},"link":null}]"#, "the answer goes to its own tab")
    try await page.run("other.disconnect(); await settle();")
    expect(try await page.text("last().message.asks.map((a) => a.id).join()"), "1", "a closed tab is no longer asked about")

    // Refused or ended: nothing stale is left, asked again later each time, never in a loop.
    try await page.run("waits.length = 0; globalThis.count = requests.length; await reply({ answers: [], refused: true });")
    expect(try await page.text("words() + (requests.length - count)"), "0", "nothing drawn, and not asked at once")
    try await page.run("broken = true")
    for _ in 0..<200 where try await page.text("waits.filter((ms) => ms >= 1000).length > 2") != "true" { try await page.run("await settle()") }
    expect(try await page.text("waits.filter((ms) => ms >= 1000).slice(0, 3).join()"), "1000,2000,4000", "waits longer each time")
    try await page.run("broken = false; globalThis.count = requests.length")
    for _ in 0..<200 where try await page.text("requests.length > count") != "true" { try await page.run("await settle()") }
    try await page.run("await answer(\(state), 'percolator://session?id=mac:s')")
    expect(try await page.text("words()"), shown, "back once it answers")

    // The address leaves the issue: with no issue left, nothing is asked.
    try await page.run("history.pushState(null, '', '/Acme/widgets'); document.body.append(document.createElement('i')); await settle(); await settle(); globalThis.count = requests.length; await reply({ answers: [] }); await settle();")
    expect(try await page.text("requests.length - count"), "0", "left the issue")
}

Task { @MainActor in
    do { try await suite() } catch { failures += 1; print("FAIL extension_tests: \(error)") }
    print("safari extension: \(checks) checks, \(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL extension_tests: timed out"); exit(1) }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
