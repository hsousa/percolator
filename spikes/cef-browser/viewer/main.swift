// CEF spike viewer: one window whose content is a BrowserPaneView showing
// the host's browser through a CALayerHost.
//
// Env:
//   PCEF_HOST=0          attach to a running host, never spawn one
//                        (default: launch out/PercolatorCEFHost.app if nothing
//                        listens, log out/host.log; stopped when the viewer
//                        quits, see HostConnection.stopSpawnedHost; run.sh
//                        viewer starts the host itself and sets this)
//   PCEF_URL             page for a spawned host (default testpage), or for a
//                        `create` sent when an attached host has no tab
//   PCEF_SOCKET          socket path override
//   PCEF_SCRIPT=resize   scripted resize 800x600 -> 1200x800 -> 600x400
//   PCEF_SCRIPT=input    scripted click/keys/IME/scroll/pinch, results in
//                        out/input.json (Script.swift)
//   PCEF_SCRIPT_PAUSE    ms between resize steps (default 1500)
//   PCEF_SCRIPT_QUIT     resize: 1 quits when done; input: quits unless 0
//   PCEF_APPLY_SCALE, PCEF_LAYER_SCALE: see BrowserPaneView.swift
// Log: out/viewer.log (and stderr), lines "[+<s since start> <epoch ms>] …".
import AppKit
import QuartzCore

// MARK: Log

enum Log {
    static let start = CACurrentMediaTime()
    nonisolated(unsafe) static var file: FileHandle?

    static func open(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
    }

    static func line(_ s: String) {
        let t = String(format: "[+%.3fs %lld] ", CACurrentMediaTime() - start, Int64(Date().timeIntervalSince1970 * 1000))
        let d = Data((t + s + "\n").utf8)
        FileHandle.standardError.write(d)
        file?.write(d)
    }
}

// MARK: App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let outDir = Bundle.main.bundleURL.deletingLastPathComponent()
    private var window: NSWindow!
    private var pane: BrowserPaneView!
    private var host: HostConnection!
    private var script: ResizeScript?
    private var inputScript: InputScript?
    private var gotContext = false

    func applicationDidFinishLaunching(_ note: Notification) {
        Log.open(outDir.appendingPathComponent("viewer.log"))
        Log.line("start pid=\(getpid()) out=\(outDir.path)")
        buildMenu()

        host = HostConnection(outDir: outDir)
        pane = BrowserPaneView(host: host)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "CEF Viewer"
        window.contentView = pane
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(pane)
        NSApp.activate()
        Log.line("window \(Int(pane.bounds.width))x\(Int(pane.bounds.height)) pt backing \(window.backingScaleFactor)")

        switch ProcessInfo.processInfo.environment["PCEF_SCRIPT"] {
        case "resize": script = ResizeScript(window: window, pane: pane, host: host)
        case "input": inputScript = InputScript(window: window, pane: pane, host: host, outDir: outDir)
        default: break
        }
        pane.onContext = { [weak self] _ in
            guard let self else { return }
            self.gotContext = true
            self.script?.begin()
            self.inputScript?.begin()
        }
        host.onConnected = { [weak self] in self?.connected() }
        host.onLost = { [weak self] in self?.pane.hostLost() }
        host.onMessage = { [weak self] m in self?.handle(m) }
        host.start()
    }

    private func connected() {
        pane.hostConnected()
        // An attached host resends ctx on connect if it has a tab; with none
        // (started without PCEF_URL), ask for one.
        guard !host.spawnedHost else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.gotContext, self.host.isConnected else { return }
                let env = ProcessInfo.processInfo.environment["PCEF_URL"] ?? ""
                let url = env.isEmpty
                    ? self.outDir.deletingLastPathComponent().appendingPathComponent("testpage/index.html").absoluteString
                    : env
                Log.line("no ctx 3 s after connect: create \(url)")
                self.host.send(["t": "create", "url": url, "w": self.pane.bounds.width, "h": self.pane.bounds.height])
                self.pane.hostConnected()  // resend geom for the new tab
            }
        }
    }

    private func handle(_ m: [String: Any]) {
        switch m["t"] as? String {
        case "ctx":
            pane.handleContext(m)
        case "title":
            window.title = "CEF Viewer: \((m["v"] as? String) ?? "")"
        case "console":
            guard let s = m["msg"] as? String else { return }
            if let d = s.data(using: .utf8), let body = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                switch body["kind"] as? String {
                case "probe": script?.handleProbe(body); return
                case "reply": inputScript?.handleReply(body); return
                default: break
                }
            }
            Log.line("console \(s.count > 300 ? String(s.prefix(300)) + "…" : s)")
        case "popup":
            Log.line("popup \((m["url"] as? String) ?? "")")
        case "text":
            pane.hostTextState(m)
        case "cursor":
            pane.hostCursor((m["type"] as? NSNumber)?.intValue ?? 0)
        case "unhandled":
            if let d = m["d"] as? String { pane.hostUnhandled(d) }
        default:
            break
        }
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit CEF Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        host.stopSpawnedHost()
        Log.line("quit (a host started by run.sh keeps running: scripts/run.sh stop)")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
