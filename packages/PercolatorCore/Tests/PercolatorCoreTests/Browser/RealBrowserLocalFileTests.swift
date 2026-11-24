import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Local files in a real host (#929, ADR 0022): a file:// page the daemon opens renders with the files beside it, its
/// committed URL is one the daemon stores, and an http(s) page can never reach file:// (Chromium's block, which the
/// ADR depends on).
extension RealBrowserHostTests {
    static let mockTitle = "Local Mock"

    /// A mockup folder (index.html + style.css + script.js + about.html); the name has a space and brackets so Chromium's
    /// escaping differs from Foundation's. `index.html` tells a framing parent it loaded.
    static func writeMock(in dir: URL) throws -> URL {
        let folder = dir.appending(path: "mock [dir]", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let index = """
            <!doctype html><html><head><title>\(mockTitle)</title><link rel="stylesheet" href="style.css">
            <script src="script.js"></script></head><body><p id="p">mock</p>
            <script>if (window.top !== window) window.top.postMessage('framed', '*');</script></body></html>
            """
        try Data(index.utf8).write(to: folder.appending(path: "index.html"))
        try Data("#p { color: rgb(1, 2, 3); }".utf8).write(to: folder.appending(path: "style.css"))
        try Data("window.__script = 1;".utf8).write(to: folder.appending(path: "script.js"))
        try Data("<!doctype html><title>About Mock</title>".utf8).write(to: folder.appending(path: "about.html"))
        return folder.appending(path: "index.html")
    }

    @Test func aLocalFilePageRendersWithItsSiblingFilesAndCommitsAStorableURL() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let index = try Self.writeMock(in: dir.url)
        let opened = URL(filePath: index.path(percentEncoded: false)).absoluteString
        try await withHost { host in
            var mark = host.mark
            try await host.client.createTab(id: "f1", url: opened, width: 801, height: 601)
            _ = try await host.event(BrowserHostEventName.title, tab: "f1", after: mark) { $0.data["title"] == Self.mockTitle }
            let committed = try #require(host.events.dropFirst(mark).last { $0.event == BrowserHostEventName.url && $0.tab == "f1" }?.data["url"])
            print("MEASURED file commit \(committed) (opened \(opened))")
            #expect(throws: Never.self) { try BrowserTabs.validate(url: committed, allowEmpty: false) }
            #expect(committed == opened || BrowserTabs.sameLocalFile(committed, opened), "\(committed) vs \(opened)")

            #expect(try await host.evaluate("f1", "window.__script") as? Int == 1, "sibling script loaded")
            #expect(try await host.evaluate("f1", "getComputedStyle(document.getElementById('p')).color") as? String == "rgb(1, 2, 3)",
                    "sibling stylesheet loaded")
            // Positive control for the http test's frame check: a file page framing the mock hears it load.
            _ = try await host.evaluate("f1", """
                (() => {
                  window.__framed = 0; window.addEventListener('message', e => { if (e.data === 'framed') window.__framed++; });
                  const frame = document.createElement('iframe'); frame.src = 'index.html'; document.body.appendChild(frame);
                  return 1;
                })()
                """)
            try await host.waitUntil("the framed mock reports") { try await host.evaluate("f1", "window.__framed") as? Int == 1 }

            // The daemon's navigation (agent origin, the tab is agent after cdp) to a sibling page.
            mark = host.mark
            let about = index.deletingLastPathComponent().appending(path: "about.html").absoluteString
            try await host.client.navigate(tab: "f1", url: about, origin: .agent)
            _ = try await host.event(BrowserHostEventName.title, tab: "f1", after: mark) { $0.data["title"] == "About Mock" }
        }
    }

    @Test func anHttpPageCannotNavigateFrameOrFetchALocalFile() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let fileURL = URL(filePath: try Self.writeMock(in: dir.url).path(percentEncoded: false)).absoluteString
        try await withHost { host in
            try await host.openTestPage("w1")
            let page = host.url("/index.html")
            let mark = host.mark
            let setup = try await host.evaluate("w1", """
                (() => {
                  window.__framed = 0; window.addEventListener('message', e => { if (e.data === 'framed') window.__framed++; });
                  const frame = document.createElement('iframe'); frame.src = '\(fileURL)'; document.body.appendChild(frame);
                  window.__fetch = 'pending'; fetch('\(fileURL)').then(() => { window.__fetch = 'loaded'; }, () => { window.__fetch = 'failed'; });
                  setTimeout(() => { location.href = '\(fileURL)'; }, 1500);
                  return 1;
                })()
                """, userGesture: true)
            try await host.waitUntil("the fetch settles") { try await host.evaluate("w1", "window.__fetch") as? String != "pending" }
            #expect(setup as? Int == 1, "setup ran: \(String(describing: setup))")
            let fetched = try await host.evaluate("w1", "window.__fetch") as? String
            #expect(fetched == "failed", "events: \(host.events.dropFirst(mark).map { "\($0.event) \($0.tab ?? "-") \($0.data)" })")
            try await Task.sleep(for: .seconds(3)) // the frame's load and the timed navigation had their chance
            let framed = try await host.evaluate("w1", "window.__framed")
            #expect(framed as? Int == 0, "the file page never loaded in a frame: \(String(describing: framed))")
            let location = try await host.evaluate("w1", "location.href") as? String
            #expect(location == page, "the page never left for file://")
            let reached = host.events.dropFirst(mark).filter { ($0.data["url"] ?? "").lowercased().hasPrefix("file:") && $0.event == BrowserHostEventName.url }
            #expect(reached.isEmpty, "\(reached)")
        }
    }
}
