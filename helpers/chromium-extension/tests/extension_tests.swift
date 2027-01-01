// The issue extension's scripts (ADR 0076) together: background.js and content.js over helpers/issue-section's, in a WebKit
// page at a github.com address (nothing is loaded from there), with a stand-in for `chrome` and the helper behind it. Run by
// scripts/browser-host/test.sh.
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
    globalThis.waits = []; globalThis.natives = []; globalThis.broken = false; globalThis.reloaded = false;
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
      id: 'obiokhikcladeplannobfjopkdhmnacn', onConnect, onInstalled: event(), onStartup: event(),
      getManifest: () => ({ version_name: '27.1 (abc)' }),
      connect: () => { if (reloaded) throw new Error('Extension context invalidated.'); const [tab, worker] = ports(); queueMicrotask(() => onConnect.fire(worker)); globalThis.tabPort = tab; return tab; },
      connectNative: (name) => { const [worker, helper] = ports(); helper.name = name; helper.got = []; helper.onMessage.addListener((m) => helper.got.push(m)); natives.push(helper); if (broken) queueMicrotask(() => helper.disconnect()); return worker; },
    } };
    globalThis.helper = () => natives.at(-1);
    globalThis.answer = async (state, link, id) => { helper().postMessage({ id: id ?? helper().got.findLast((m) => m.url).id, state, link }); await settle(); };
    globalThis.roots = new Map();
    const attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (options) { const r = attach.call(this, options); roots.set(this, r); return r; };
    globalThis.words = () => [...document.querySelectorAll('[role=region][aria-label=Percolator]')].map((h) => [...roots.get(h).querySelectorAll('.s > *')].map((e) => e.textContent).join('|')).join();
    globalThis.said = () => JSON.stringify(helper().got);
    """

    init(at address: String = "https://github.com/Acme/widgets/issues/42", setup: String = "") async throws {
        super.init()
        view.navigationDelegate = self
        let html = try String(contentsOf: helpers.appending(path: "issue-section/tests/pages/issue.html"), encoding: .utf8)
        await withCheckedContinuation { loaded = $0; view.loadHTMLString(html, baseURL: URL(string: address)) }
        try await run(Self.fake + setup)
        for script in ["issue-section/github.js", "issue-section/section.js"] { try await load(script) }
        // `act` is what the section calls after a person's click, which its own tests cover.
        try await run("const real = percolatorSection; globalThis.percolatorSection = (site, c) => { globalThis.act = (issue) => c.act({ issue }); return real(site, c); };")
        try await load("chromium-extension/background.js")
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
    expect(try await page.text("helper().name"), "com.butitworks.percolator.issues", "the release extension's helper")
    expect(try await page.text("said()"), #"[{"hello":"27.1 (abc)"},{"id":1,"url":"https://github.com/acme/widgets/issues/42"}]"#, "its version, then the tab's issue")
    expect(try await page.text("words()"), "", "nothing before the answer")
    try await page.run("await answer(\(state), 'percolator://session?id=mac:s')")
    expect(try await page.text("words()"), shown, "the session")

    // Links: only for the issue that is shown, only ours.
    try await page.run("act('acme/widgets#7'); await settle();")
    expect(page.opened.joined(separator: " "), "", "a click about another issue")
    try await page.run("act('acme/widgets#42'); await settle();")
    expect(page.opened.joined(separator: " "), "percolator://session?id=mac:s", "a click opens the app")
    try await page.run("await answer(\(state), 'javascript:alert(1)'); act('acme/widgets#42'); await answer(\(state), 'percolator://pair?v=1'); act('acme/widgets#42'); await settle();")
    expect(String(page.opened.count), "1", "no other link is followed")
    try await page.run("await answer({ issue: 'acme/widgets#7' }, null)")
    expect(try await page.text("words()"), shown, "a late answer about another issue")

    // The helper ends: nothing stale is left, and it is started again, later each time.
    try await page.run("broken = true; waits.length = 0; helper().disconnect(); await settle(); ")
    expect(try await page.text("words()"), "", "nothing drawn without the helper")
    for _ in 0..<200 where try await page.text("natives.length > 3") != "true" { try await page.run("await settle()") }
    expect(try await page.text("waits.filter((ms) => ms >= 1000).slice(0, 3).join()"), "1000,2000,4000", "waits longer each time")
    try await page.run("broken = false")
    let before = try await page.text("natives.length")
    for _ in 0..<200 where try await page.text("natives.length") == before { try await page.run("await settle()") }
    try await page.run("await settle(); await answer(\(state), 'percolator://session?id=mac:s')")
    expect(try await page.text("words()"), shown, "back once the helper answers")

    // The browser stopped the worker: the page connects again.
    try await page.run("tabPort.disconnect(); tabPort.onDisconnect.fire(); await settle(); await settle(); await settle();")
    expect(try await page.text("helper().got.filter((m) => m.url).length > 0"), "true", "asks again")
    try await page.run("await answer(\(state), 'percolator://session?id=mac:s')")
    expect(try await page.text("words()"), shown, "and draws again")

    // The address leaves the issue: the tab's question ends, and with no tab left so does the helper.
    try await page.run("globalThis.last = helper(); history.pushState(null, '', '/Acme/widgets'); document.body.append(document.createElement('i')); await settle(); await settle();")
    expect(try await page.text("JSON.stringify(last.got.at(-1)) + last.open"), #"{"id":2}false"#, "left the issue")

    // Reloaded in the browser: the old script goes quiet.
    let old = try await Page()
    try await old.run("await answer(\(state), 'percolator://session?id=mac:s'); reloaded = true; tabPort.onDisconnect.fire(); await settle(); await settle(); await settle();")
    expect(try await old.text("words()"), "", "a reloaded extension's old page draws nothing")

    // Says hello once on install, with no tab, then leaves.
    let installed = try await Page(at: "https://github.com/Acme/widgets")
    expect(try await installed.text("natives.length"), "0", "no issue, no helper")
    try await installed.run("chrome.runtime.onInstalled.fire(); await settle();")
    expect(try await installed.text("said()"), #"[{"hello":"27.1 (abc)"}]"#, "hello on install")
    for _ in 0..<200 where try await installed.text("helper().open") == "true" { try await installed.run("await settle()") }
    expect(try await installed.text("helper().open"), "false", "and leaves")

    let debug = try await Page(setup: "chrome.runtime.id = 'fombbmnpkmemjccpbaljcfcndbdkihld';")
    expect(try await debug.text("helper().name"), "com.butitworks.percolator.debug.issues", "the debug extension's helper")
}

Task { @MainActor in
    do { try await suite() } catch { failures += 1; print("FAIL extension_tests: \(error)") }
    print("extension: \(checks) checks, \(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL extension_tests: timed out"); exit(1) }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
