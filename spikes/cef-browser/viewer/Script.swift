// Scripted runs (PCEF_SCRIPT): resize and input. Both start after the first
// ctx and read page state back through the host's `eval` (the page answers
// with a "PCEF:" console line the host relays).
import AppKit
import QuartzCore

// MARK: Resize script

/// After the first ctx: for each size, set the window's content size, then
/// ask the page (eval) for [innerWidth, innerHeight, devicePixelRatio] every
/// 20 ms until it matches the pane's point size (or 1.5 s pass), and log
///   page WxH dpr D (window WxH pt) after <ms> ms since geom
/// The time is geom-sent to probe-reply-received, so it includes one probe
/// round trip (upper bound on when the page saw the new size).
@MainActor
final class ResizeScript {
    private let window: NSWindow
    private let pane: BrowserPaneView
    private let host: HostConnection
    private let sizes: [NSSize] = [NSSize(width: 800, height: 600), NSSize(width: 1200, height: 800),
                                   NSSize(width: 600, height: 400)]
    private let pause: Double
    private var step = -1
    private var seq = 0
    private var probing = false
    private var stepStart: CFTimeInterval = 0
    private(set) var started = false

    init(window: NSWindow, pane: BrowserPaneView, host: HostConnection) {
        self.window = window
        self.pane = pane
        self.host = host
        pause = (Double(ProcessInfo.processInfo.environment["PCEF_SCRIPT_PAUSE"] ?? "") ?? 1500) / 1000
    }

    func begin() {
        guard !started else { return }
        started = true
        Log.line("script resize: \(sizes.map { "\(Int($0.width))x\(Int($0.height))" }.joined(separator: " -> ")) pause \(Int(pause * 1000)) ms")
        // Let the first frame land before the first step.
        after(pause) { $0.next() }
    }

    private func next() {
        step += 1
        guard step < sizes.count else {
            Log.line("script done")
            if ProcessInfo.processInfo.environment["PCEF_SCRIPT_QUIT"] == "1" { NSApp.terminate(nil) }
            return
        }
        let s = sizes[step]
        let before = host.lastGeomSentAt
        // One setFrame (size + centred origin), so one geom goes out.
        var f = window.frameRect(forContentRect: NSRect(origin: .zero, size: s))
        if let vis = window.screen?.visibleFrame {
            f.origin = NSPoint(x: (vis.midX - f.width / 2).rounded(), y: (vis.midY - f.height / 2).rounded())
        }
        window.setFrame(f, display: true)
        pane.sendGeometry()  // no-op if unchanged (deduped)
        if host.lastGeomSentAt == before {
            Log.line("step \(step + 1): window already \(Int(s.width))x\(Int(s.height)), no new geom (timing from the last geom)")
        }
        pane.dumpLayers("script step \(step + 1)")
        stepStart = CACurrentMediaTime()
        probing = true
        probe()
    }

    private func probe() {
        guard probing else { return }
        if CACurrentMediaTime() - stepStart > 1.5 {
            probing = false
            Log.line("step \(step + 1): no matching page size within 1500 ms")
            after(pause) { $0.next() }
            return
        }
        seq += 1
        let js = "console.log('PCEF:'+JSON.stringify({kind:'probe',seq:\(seq),v:[innerWidth,innerHeight,devicePixelRatio]}))"
        host.send(["t": "eval", "js": js])
        after(0.02) { $0.probe() }
    }

    /// Console relay body `{"kind":"probe","seq":…,"v":[w,h,dpr]}`.
    func handleProbe(_ body: [String: Any]) {
        guard probing, let v = body["v"] as? [NSNumber], v.count == 3 else { return }
        let pw = v[0].intValue, ph = v[1].intValue, dpr = v[2].doubleValue
        let ww = Int(pane.bounds.width.rounded()), wh = Int(pane.bounds.height.rounded())
        guard pw == ww, ph == wh else { return }
        probing = false
        let ms = (CACurrentMediaTime() - host.lastGeomSentAt) * 1000
        Log.line(String(format: "page %dx%d dpr %g (window %dx%d pt) after %.0f ms since geom", pw, ph, dpr, ww, wh, ms))
        after(pause) { $0.next() }
    }

    private func after(_ s: Double, _ f: @escaping @MainActor (ResizeScript) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
    }
}

// MARK: Input script

/// PCEF_SCRIPT=input, against testpage/index.html. Scripted input goes
/// through the pane's own forwarding path (its responder methods, or
/// `forward` for events AppKit can't construct); nothing is posted to the
/// OS, so the real mouse and other apps are untouched.
///   1. click into the page's <input>
///   2. keys: h i, ⌥e e (dead key), Delete, ⌥e e
///   3. IME composition through the pane's NSTextInputClient (´ → é, か → 漢字)
///   4. ⌘A (page select-all), ⌘K (unused by the page: bounced back), →;
///      then ⌘ and Shift press/release (flagsChanged), logs `flagsChanged ok`
///      with whether the host still answers
///   5. trackpad scroll: phase began, 10 changed, ended, 20 momentum events
///      decaying ×0.85, momentum end
///   6. pinch: gesture began, 6 × +0.08, ended
/// Each step logs `SENT {"what":…,"t":<epoch ms>}`. At the end the page's
/// `window.__events`, the field value and a per-frame scrollY trace are read
/// back and written with the derived numbers to out/input.json; then the
/// viewer quits (PCEF_SCRIPT_QUIT=0 keeps it open).
@MainActor
final class InputScript {
    private let window: NSWindow
    private let pane: BrowserPaneView
    private let host: HostConnection
    private let outDir: URL
    private var started = false
    private var seq = 0
    private var waiting: [Int: CheckedContinuation<Any?, Never>] = [:]
    private var sent: [[String: Any]] = []
    private var textStates: [[String: Any]] = []
    private var keyCalls: [[String: Any]] = []
    private var pinchEvents: [[String: Any]] = []
    /// Keys are built with NSEvent.keyEvent (fixed characters: the text system
    /// inserts them as is, so ⌥e gives "" rather than a dead key).
    /// PCEF_SCRIPT_KEYS=cg builds them with CGEvent(keyboardEventSource:)
    /// instead (layout data, so ⌥e is a real dead key in the text system).
    /// Open issue: with cg keys only the first key's text reached the page
    /// and no composition events fired (see the task report).
    private let useCGKeys = ProcessInfo.processInfo.environment["PCEF_SCRIPT_KEYS"] == "cg"

    init(window: NSWindow, pane: BrowserPaneView, host: HostConnection, outDir: URL) {
        self.window = window
        self.pane = pane
        self.host = host
        self.outDir = outDir
        pane.onTextState = { [weak self] sel, marked, rect in
            self?.textStates.append([
                "t": BrowserPaneView.nowMs(),
                "sel": [sel.location == NSNotFound ? -1 : sel.location, sel.length],
                "marked": [marked.location == NSNotFound ? -1 : marked.location, marked.length],
                "rect": [Double(rect.origin.x), Double(rect.origin.y), Double(rect.width), Double(rect.height)],
            ])
        }
    }

    func begin() {
        guard !started else { return }
        started = true
        Task { await self.run() }
    }

    // MARK: Page access

    /// Console relay body `{"kind":"reply","seq":…,"v":…}`.
    func handleReply(_ body: [String: Any]) {
        guard let s = (body["seq"] as? NSNumber)?.intValue, let c = waiting.removeValue(forKey: s) else { return }
        c.resume(returning: body["v"] ?? NSNull())
    }

    /// Evaluates a JS expression in the page and returns its JSON value.
    private func eval(_ expr: String, timeout: Double = 3) async -> Any? {
        seq += 1
        let s = seq
        let js = "(()=>{let v;try{v=(\(expr))}catch(e){v={error:String(e)}};"
            + "console.log('PCEF:'+JSON.stringify({kind:'reply',seq:\(s),v}))})()"
        host.send(["t": "eval", "js": js])
        return await withCheckedContinuation { (c: CheckedContinuation<Any?, Never>) in
            waiting[s] = c
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    guard let c = self?.waiting.removeValue(forKey: s) else { return }
                    Log.line("eval \(s) timed out")
                    c.resume(returning: nil)
                }
            }
        }
    }

    private func sleep(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
    }

    private func mark(_ what: String) {
        let t = BrowserPaneView.nowMs()
        sent.append(["what": what, "t": t])
        Log.line(String(format: "SENT {\"what\":\"%@\",\"t\":%.3f}", what, t))
    }

    private static func json(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else {
            return "\(v)"
        }
        return String(decoding: d, as: UTF8.self)
    }

    // MARK: Synthesized input (pane-local points, top-left origin)

    private func windowPoint(_ tl: NSPoint) -> NSPoint {
        pane.convert(NSPoint(x: tl.x, y: pane.bounds.height - tl.y), to: nil)
    }

    private func paneBottomLeft(_ tl: NSPoint) -> NSPoint { NSPoint(x: tl.x, y: pane.bounds.height - tl.y) }

    private func click(_ tl: NSPoint) {
        let w = windowPoint(tl)
        let ts = ProcessInfo.processInfo.systemUptime
        guard let d = NSEvent.mouseEvent(with: .leftMouseDown, location: w, modifierFlags: [], timestamp: ts,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                         clickCount: 1, pressure: 1),
              let u = NSEvent.mouseEvent(with: .leftMouseUp, location: w, modifierFlags: [], timestamp: ts,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 2,
                                         clickCount: 1, pressure: 0) else {
            Log.line("click: could not build events")
            return
        }
        mark("click")
        pane.mouseDown(with: d)
        pane.mouseUp(with: u)
    }

    private func key(_ code: UInt16, _ chars: String, _ raw: String, _ mods: NSEvent.ModifierFlags = [],
                     label: String) {
        let ts = ProcessInfo.processInfo.systemUptime
        var d: NSEvent?, u: NSEvent?
        if useCGKeys {
            // Built (never posted) the way the HID system makes a key event,
            // so it carries the keyboard layout's data (dead keys).
            var flags = CGEventFlags()
            if mods.contains(.option) { flags.insert(.maskAlternate) }
            if mods.contains(.command) { flags.insert(.maskCommand) }
            if mods.contains(.shift) { flags.insert(.maskShift) }
            if mods.contains(.control) { flags.insert(.maskControl) }
            if mods.contains(.numericPad) { flags.insert(.maskNumericPad) }
            if mods.contains(.function) { flags.insert(.maskSecondaryFn) }
            let cd = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
            let cu = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
            cd?.flags = flags
            cu?.flags = flags
            d = cd.flatMap { NSEvent(cgEvent: $0) }
            u = cu.flatMap { NSEvent(cgEvent: $0) }
        } else {
            d = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ts,
                                 windowNumber: window.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: raw, isARepeat: false, keyCode: code)
            u = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: mods, timestamp: ts,
                                 windowNumber: window.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: raw, isARepeat: false, keyCode: code)
        }
        guard let d, let u else {
            Log.line("key \(label): could not build events")
            return
        }
        mark("key:\(label)")
        if mods.contains(.command) {
            let took = pane.performKeyEquivalent(with: d)
            Log.line("OPS key=\(label) performKeyEquivalent=\(took)")
            keyCalls.append(["key": label, "performKeyEquivalent": took])
        } else {
            pane.keyDown(with: d)
            let calls = pane.lastCalls
            Log.line("OPS key=\(label) chars=\(Self.json([d.characters ?? "", d.charactersIgnoringModifiers ?? ""])) "
                + "calls=\(Self.json(calls)) active=\(NSApp.isActive) key=\(window.isKeyWindow)")
            keyCalls.append(["key": label, "calls": calls, "active": NSApp.isActive, "keyWindow": window.isKeyWindow])
        }
        pane.keyUp(with: u)
    }

    /// A modifier press or release as the window delivers it (flagsChanged),
    /// through the pane's own flagsChanged (the real forwarding path).
    private func modifier(_ code: UInt16, _ flags: NSEvent.ModifierFlags, label: String) -> NSEvent? {
        let ts = ProcessInfo.processInfo.systemUptime
        var e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ts,
                                 windowNumber: window.windowNumber, context: nil, characters: "",
                                 charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
        if e?.cgEvent == nil, let cg = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
            cg.type = .flagsChanged
            var f = CGEventFlags()
            if flags.contains(.command) { f.insert(.maskCommand) }
            if flags.contains(.shift) { f.insert(.maskShift) }
            cg.flags = f
            e = NSEvent(cgEvent: cg)
        }
        guard let e, e.type == .flagsChanged else {
            Log.line("modifier \(label): could not build a flagsChanged event")
            return nil
        }
        mark("mod:\(label)")
        pane.flagsChanged(with: e)
        return e
    }

    private func scroll(phase: Int64, momentum: Int64, dy: Int32, at tl: NSPoint) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0,
                               wheel3: 0) else { return }
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        guard let e = NSEvent(cgEvent: cg) else { return }
        pane.forward(e, at: paneBottomLeft(tl))
    }

    /// A trackpad pinch the way the HID system reports one: a gesture CGEvent
    /// (type 29) carrying a zoom (HID type 8) value and phase (undocumented
    /// fields 110, 113, 132).
    private func pinch(phase: Int64, by m: Double, at tl: NSPoint) {
        guard let cg = CGEvent(source: nil), let type = CGEventType(rawValue: 29),
              let fType = CGEventField(rawValue: 110), let fMag = CGEventField(rawValue: 113),
              let fPhase = CGEventField(rawValue: 132) else {
            Log.line("pinch: could not build event")
            return
        }
        cg.type = type
        cg.setIntegerValueField(fType, value: 8)
        cg.setDoubleValueField(fMag, value: m)
        cg.setIntegerValueField(fPhase, value: phase)
        guard let e = NSEvent(cgEvent: cg) else {
            Log.line("pinch: no NSEvent for the gesture CGEvent")
            return
        }
        let mag = e.type == .magnify ? e.magnification : 0
        Log.line("PINCH cgphase=\(phase) type=\(e.type.rawValue) phase=\(e.phase.rawValue) magnification=\(mag)")
        pinchEvents.append(["cgPhase": phase, "nsType": e.type.rawValue, "nsPhase": e.phase.rawValue,
                            "magnification": mag])
        pane.forward(e, at: paneBottomLeft(tl))
    }

    // MARK: Run

    private func run() async {
        Log.line("script input: start (active \(NSApp.isActive) key \(window.isKeyWindow))")
        await sleep(1.5)  // let the page settle
        window.makeFirstResponder(pane)
        pane.forceFocus = true
        // AppKit activates the text input context only in the key window of
        // the active app; a viewer launched from a background shell is
        // refused activation, so activate it by hand (dead-key and IME state
        // live in the context).
        let wasCurrent = NSTextInputContext.current === pane.inputContext
        if !NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            let ok = NSRunningApplication.current.activate(from: front ?? NSRunningApplication.current, options: [])
            await sleep(0.3)
            Log.line("activate from \(front?.localizedName ?? "?") requested=\(ok) active=\(NSApp.isActive) key=\(window.isKeyWindow)")
        }
        if !NSApp.isActive { pane.inputContext?.activate() }
        Log.line("input context \(pane.inputContext.map { "\($0)" } ?? "nil") current before \(wasCurrent) "
            + "after \(NSTextInputContext.current === pane.inputContext) layout \(pane.inputContext?.selectedKeyboardInputSource ?? "?")")
        await sleep(0.3)

        // Field position (CSS px = points; top-left origin).
        let rect = await eval("(r=>[r.left,r.top,r.width,r.height])(document.getElementById('field').getBoundingClientRect())")
        var field = NSPoint(x: 560, y: 180)
        if let r = rect as? [NSNumber], r.count == 4 {
            field = NSPoint(x: r[0].doubleValue + r[2].doubleValue / 2, y: r[1].doubleValue + r[3].doubleValue / 2)
        }
        Log.line("field center \(field)")

        // 1. Click.
        click(field)
        await sleep(0.4)
        let focused = await eval("document.activeElement && document.activeElement.id")

        // 2. Keys (Delete removes the first é; the second dead key makes é again).
        let keys: [(UInt16, String, String, NSEvent.ModifierFlags, String)] = [
            (4, "h", "h", [], "h"),
            (34, "i", "i", [], "i"),
            (14, "", "e", .option, "opt-e"),
            (14, "e", "e", [], "e"),
            (51, "\u{7f}", "\u{7f}", [], "delete"),
            (14, "", "e", .option, "opt-e"),
            (14, "e", "e", [], "e"),
        ]
        for k in keys {
            key(k.0, k.1, k.2, k.3, label: k.4)
            await sleep(0.1)
        }
        await sleep(0.3)
        let typed = await eval("document.getElementById('field').value")

        // 3. IME composition, as the text system calls the client for ⌥e e
        // and a Japanese conversion (outside a key press: sent as `text`).
        let none = NSRange(location: NSNotFound, length: 0)
        mark("ime")
        pane.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        pane.insertText("é", replacementRange: none)
        pane.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        pane.setMarkedText("漢字", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        let composing = pane.hasMarkedText()
        pane.insertText("漢字", replacementRange: none)
        await sleep(0.4)
        let afterIme = await eval("document.getElementById('field').value")

        // 4. Shortcuts.
        key(0, "a", "a", .command, label: "cmd-a")
        await sleep(0.3)
        let selAll = await eval("(f=>[f.selectionStart,f.selectionEnd,f.value.length])(document.getElementById('field'))")
        key(40, "k", "k", .command, label: "cmd-k")
        await sleep(0.3)
        key(124, "\u{F703}", "\u{F703}", [.numericPad, .function], label: "right")
        await sleep(0.3)
        let selRight = await eval("(f=>[f.selectionStart,f.selectionEnd,f.value.length])(document.getElementById('field'))")

        // 4b. Regression: ⌘ and Shift press/release (flagsChanged) through the
        // pane's flagsChanged. A ⌘ press used to come back from the host as
        // `unhandled`, and reading its characters aborted the viewer. Also
        // hands a flagsChanged straight to hostUnhandled (what such a host
        // sends), which must be ignored.
        let cmdDown = modifier(55, .command, label: "cmd-down")
        await sleep(0.15)
        _ = modifier(55, [], label: "cmd-up")
        await sleep(0.15)
        _ = modifier(56, .shift, label: "shift-down")
        await sleep(0.15)
        _ = modifier(56, [], label: "shift-up")
        await sleep(0.3)
        if let d = cmdDown?.cgEvent?.data as Data? { pane.hostUnhandled(d.base64EncodedString()) }
        let modKeys = await eval("__events.filter(e=>(e.type==='keydown'||e.type==='keyup')&&(e.key==='Meta'||e.key==='Shift'))"
            + ".map(e=>e.type+':'+e.key+':'+e.isTrusted)")
        let hostAlive = modKeys != nil && host.isConnected
        Log.line("flagsChanged ok (viewer alive; host alive=\(hostAlive) page saw \(Self.json(modKeys ?? NSNull())))")

        // 5. Scroll with phases and momentum, over the page body.
        _ = await eval("(scrollTo(0,0), window.__scroll=[], (function f(){__scroll.push([performance.timeOrigin+performance.now(),scrollY,"
            + "visualViewport.scale]);if(__scroll.length<1200) requestAnimationFrame(f)})(), 1)")
        await sleep(0.3)
        let at = NSPoint(x: 200, y: 400)
        mark("scroll")
        scroll(phase: 1, momentum: 0, dy: 0, at: at)
        for _ in 0..<10 {
            await sleep(0.016)
            scroll(phase: 2, momentum: 0, dy: -24, at: at)
        }
        await sleep(0.016)
        mark("scroll-ended")
        scroll(phase: 4, momentum: 0, dy: 0, at: at)
        for i in 0..<20 {
            await sleep(0.016)
            let dy = -Int32(30 * pow(0.85, Double(i))) - 1
            scroll(phase: 0, momentum: i == 0 ? 1 : 2, dy: dy, at: at)
        }
        await sleep(0.016)
        mark("momentum-end")
        scroll(phase: 0, momentum: 3, dy: 0, at: at)
        await sleep(2.0)

        // 6. Pinch.
        let zoomProbe = "[visualViewport.scale, innerWidth, devicePixelRatio, scrollY]"
        let beforePinch = await eval(zoomProbe)
        let pat = NSPoint(x: 400, y: 300)
        mark("pinch")
        pinch(phase: 1, by: 0, at: pat)
        for _ in 0..<6 {
            await sleep(0.016)
            pinch(phase: 2, by: 0.08, at: pat)
        }
        await sleep(0.016)
        pinch(phase: 4, by: 0, at: pat)
        await sleep(1.0)
        let afterPinch = await eval(zoomProbe)

        // Read back.
        let result = await eval("({events: __events.filter(e=>e.type!=='pointermove'),"
            + " moves: __events.filter(e=>e.type==='pointermove').length,"
            + " moveUntrusted: __events.filter(e=>e.type==='pointermove'&&!e.isTrusted).length,"
            + " value: document.getElementById('field').value, scroll: window.__scroll||[],"
            + " skew: (()=>{const d0=Date.now();let d,p;do{p=performance.timeOrigin+performance.now();d=Date.now()}"
            + "while(d===d0);return p-d})(), scrollY})", timeout: 5)
        write(result as? [String: Any] ?? [:], extra: [
            "fieldRect": rect ?? NSNull(), "activeAfterClick": focused ?? NSNull(), "valueAfterKeys": typed ?? NSNull(),
            "valueAfterIme": afterIme ?? NSNull(), "markedWhileComposing": composing,
            "selectionAfterCmdA": selAll ?? NSNull(), "selectionAfterRight": selRight ?? NSNull(),
            "pinchBefore": beforePinch ?? NSNull(), "pinchAfter": afterPinch ?? NSNull(),
            "modifierKeys": modKeys ?? NSNull(), "hostAliveAfterModifiers": hostAlive,
        ])
        Log.line("script done")
        if ProcessInfo.processInfo.environment["PCEF_SCRIPT_QUIT"] != "0" { NSApp.terminate(nil) }
    }

    // MARK: Results

    private func sentAt(_ what: String) -> Double? {
        (sent.first { $0["what"] as? String == what }?["t"] as? Double)
    }

    private func write(_ page: [String: Any], extra: [String: Any]) {
        let events = page["events"] as? [[String: Any]] ?? []
        // Page times are performance.timeOrigin + now(); the SENT marks use the
        // wall clock (same Mac). `skew` = page clock - wall clock, read in the
        // page at the instant Date.now() ticks to a new ms (so not limited to
        // Date's 1 ms resolution).
        let skew = (page["skew"] as? NSNumber)?.doubleValue ?? 0
        func t(_ e: [String: Any]) -> Double { ((e["t"] as? NSNumber)?.doubleValue ?? 0) - skew }
        func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

        // Click → first pointerdown after it.
        var click: [String: Any] = [:]
        if let s = sentAt("click"), let pd = events.first(where: { $0["type"] as? String == "pointerdown" && t($0) >= s - 50 }) {
            click = ["sent": s, "pointerdown": t(pd), "ms": round3(t(pd) - s), "isTrusted": pd["isTrusted"] ?? NSNull()]
        }
        // Keys in order → keydowns in order.
        let keyMarks = sent.filter { ($0["what"] as? String)?.hasPrefix("key:") ?? false }
        var keydowns = events.filter { $0["type"] as? String == "keydown" }.sorted { t($0) < t($1) }
        var keyRows: [[String: Any]] = []
        for m in keyMarks {
            let s = m["t"] as? Double ?? 0
            guard let i = keydowns.firstIndex(where: { t($0) >= s - 2 }) else {
                keyRows.append(["what": m["what"] ?? "", "sent": s, "keydown": NSNull()])
                continue
            }
            let kd = keydowns.remove(at: i)
            keyRows.append(["what": m["what"] ?? "", "sent": s, "key": kd["key"] ?? NSNull(), "ms": round3(t(kd) - s),
                            "isTrusted": kd["isTrusted"] ?? NSNull()])
        }
        let keyMs = keyRows.compactMap { $0["ms"] as? Double }

        // Scroll trace (viewer clock).
        let raw = page["scroll"] as? [[NSNumber]] ?? []
        let trace: [(Double, Double)] = raw.compactMap {
            $0.count >= 2 ? ($0[0].doubleValue - skew, $0[1].doubleValue) : nil
        }
        // visualViewport.scale per frame from the pinch on, changes only.
        var scaleTrace: [[Double]] = []
        for s in raw where s.count >= 3 && s[0].doubleValue - skew >= (sentAt("pinch") ?? .infinity) - 20 {
            let v = s[2].doubleValue
            if scaleTrace.last?[1] != v { scaleTrace.append([round3(s[0].doubleValue - skew), v]) }
        }
        func yAt(_ time: Double?) -> Double? {
            guard let time else { return nil }
            return trace.last { $0.0 <= time }?.1 ?? trace.first?.1
        }
        var lastChange: Double?
        for i in 1..<max(trace.count, 1) where trace[i].1 != trace[i - 1].1 { lastChange = trace[i].0 }
        let ended = sentAt("scroll-ended"), momEnd = sentAt("momentum-end")
        let wheel = events.filter { $0["type"] as? String == "wheel" }
        let pinchStart = sentAt("pinch") ?? .infinity
        let scrollWheel = wheel.filter { t($0) < pinchStart }
        let pinchWheel = wheel.filter { t($0) >= pinchStart }
        let finalY = trace.last?.1 ?? 0
        let scroll: [String: Any] = [
            "wheelEvents": scrollWheel.count,
            "wheelDeltaSum": scrollWheel.reduce(0.0) { $0 + ((($1["dy"] as? NSNumber)?.doubleValue) ?? 0) },
            "yAtGestureEnd": yAt(ended) ?? NSNull(),
            "yAtMomentumEnd": yAt(momEnd) ?? NSNull(),
            "yFinal": finalY,
            "lastChangeMsAfterMomentumEnd": (lastChange != nil && momEnd != nil) ? round3(lastChange! - momEnd!) : NSNull(),
            "lastChangeMsAfterGestureEnd": (lastChange != nil && ended != nil) ? round3(lastChange! - ended!) : NSNull(),
            "scrolledAfterGestureEnd": finalY > (yAt(ended) ?? 0),
            "pageLeftScrolled": finalY > 0,
            "traceSamples": trace.count,
            "trace": trace.filter { $0.0 >= (sentAt("scroll") ?? 0) - 50 }.prefix(240).map { [round3($0.0), $0.1] },
        ]
        let pinch: [String: Any] = [
            "events": pinchEvents,
            "before": extra["pinchBefore"] ?? NSNull(), "after": extra["pinchAfter"] ?? NSNull(),
            "wheelEvents": pinchWheel.count,
            "ctrlWheelEvents": pinchWheel.filter { ($0["ctrl"] as? Bool) == true }.count,
            "ctrlWheelDy": pinchWheel.map { $0["dy"] ?? NSNull() },
            "scaleTrace": scaleTrace,
            "note": "before/after = [visualViewport.scale, innerWidth, devicePixelRatio, scrollY]",
        ]
        let comp = events.filter { ($0["type"] as? String)?.hasPrefix("composition") ?? false }
            .map { ["type": $0["type"] ?? "", "data": $0["data"] ?? NSNull(), "isTrusted": $0["isTrusted"] ?? NSNull()] }
        let untrusted = events.filter { ($0["isTrusted"] as? Bool) != true }
        let moveUntrusted = (page["moveUntrusted"] as? NSNumber)?.intValue ?? 0
        let value = page["value"] as? String ?? ""
        let paneRect = pane.screenRect
        var caret: [String: Any] = ["states": textStates.count]
        if let last = textStates.last, let r = last["rect"] as? [Double], r.count == 4 {
            caret["last"] = last
            caret["paneScreenRect"] = [Double(paneRect.origin.x), Double(paneRect.origin.y),
                                       Double(paneRect.width), Double(paneRect.height)]
            caret["insidePane"] = paneRect.contains(NSPoint(x: r[0], y: r[1]))
            // Where the caret is in the page (CSS px, top-left), from the
            // screen rect: should land inside the field after typing.
            caret["lastInPage"] = [r[0] - paneRect.minX, paneRect.maxY - r[1] - r[3], r[2], r[3]]
            caret["fieldRect"] = extra["fieldRect"] ?? NSNull()
        }
        caret["duringComposition"] = textStates.filter { ($0["marked"] as? [Int])?.first ?? -1 >= 0 }.count
        let summary: [String: Any] = [
            "allTrusted": untrusted.isEmpty && moveUntrusted == 0,
            "eventsChecked": events.count + ((page["moves"] as? NSNumber)?.intValue ?? 0),
            "untrusted": untrusted.count + moveUntrusted,
            "clickToPointerdownMs": click["ms"] ?? NSNull(),
            "keyToKeydownMs": [
                "min": keyMs.min().map { $0 as Any } ?? NSNull(),
                "max": keyMs.max().map { $0 as Any } ?? NSNull(),
                "mean": keyMs.isEmpty ? NSNull() as Any : round3(keyMs.reduce(0, +) / Double(keyMs.count)) as Any,
                "n": keyMs.count,
            ] as [String: Any],
            "valueAfterKeys": extra["valueAfterKeys"] ?? NSNull(),
            // NSEvent keys carry fixed characters, so ⌥e inserts "" (no dead
            // key): "hie". CGEvent keys go through the layout: "hié".
            "typedTextExpected": useCGKeys ? "hié" : "hie",
            "typedTextOk": (extra["valueAfterKeys"] as? String) == (useCGKeys ? "hié" : "hie"),
            "imeStringInInput": value.contains("漢字"),
            "finalValue": value,
            "scrollLeftPageScrolled": finalY > 0,
            "momentumAfterGestureEnd": finalY > (yAt(ended) ?? 0),
            "pinchZoomed": pinchChanged(extra),
            "modifiersHostAlive": extra["hostAliveAfterModifiers"] ?? false,
            "modifierKeys": extra["modifierKeys"] ?? NSNull(),
        ]
        let doc: [String: Any] = [
            "summary": summary,
            "clockSkewMs": round3(skew),
            "sent": sent,
            "click": click,
            "keys": keyRows,
            "keyCalls": keyCalls,
            "composition": comp,
            "caret": caret,
            "scroll": scroll,
            "pinch": pinch,
            "extra": extra,
            "untrustedEvents": untrusted,
            "textStates": textStates,
            "pageEvents": events,
        ]
        let url = outDir.appendingPathComponent("input.json")
        if JSONSerialization.isValidJSONObject(doc),
           let d = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: url)
            Log.line("wrote \(url.path)")
        } else {
            Log.line("input.json: not valid JSON")
        }
        Log.line("summary \(Self.json(summary))")
    }

    private func pinchChanged(_ extra: [String: Any]) -> Bool {
        guard let b = extra["pinchBefore"] as? [NSNumber], let a = extra["pinchAfter"] as? [NSNumber],
              b.count >= 3, a.count >= 3 else { return false }
        return b[0] != a[0] || b[1] != a[1] || b[2] != a[2]
    }
}
