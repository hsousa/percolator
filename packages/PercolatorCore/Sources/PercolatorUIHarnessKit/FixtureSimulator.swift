import CoreGraphics
import Foundation

/// The iOS lane's copy of the Mac UI tests' `FakeSimulator` (#294; apps can't import Core: keep both in step). Every
/// `FixtureDaemon` runs against it (`FixtureDaemon.environment`), so no iOS UI test reaches this Mac's real simulators.
///
/// Scripted stand-ins for `xcrun simctl` and `percolator-sim-worker` (the DEBUG daemon runs them through
/// `PERCOLATOR_SIMCTL` / `PERCOLATOR_SIM_WORKER`), so a UI test drives the simulator tab with no Xcode simulator at all. Both are `#!/bin/zsh -f` (no user startup files, builtins only but `base64`).
///
/// simctl state lives in `<home>/fake-sim/<udid>.<key>` (`state` Booted/Shutdown, `appearance`, `content_size`,
/// `increase_contrast`, `erased` marker, the worker's `fold`): `list devices -j` lists the three devices below on
/// "iOS 27.0" with their `deviceTypeIdentifier` (device frames: `writeChrome`),`boot`/`shutdown` write the state, `erase` touches `<udid>.erased`, `ui <udid> <key> [value]` reads
/// (defaults light / large / disabled) or writes, `location …` succeeds, `io … screenshot … <file>` writes a 1×1 PNG to
/// the last argument, anything else exits 1 "unsupported".
///
/// With `<home>/fake-sim/<udid>.largeshot` the screenshot is the pre-written noise PNG
/// `<home>/fake-sim/large.png` (> 8 MiB: the daemon downscales it and offers the full capture, #312).
///
/// The worker (argument 1 = udid) answers `hello` with `hid,rotation,keyboard` (plus `fold` for the Duo; `framebuffer`
/// only when `<home>/fake-sim/<udid>.framebuffer` exists (`FixtureSpec.simulatorFramebuffer`, before the attach): then
/// `ringStart` names a ring that does not exist (390x844), so the surface mounts its touch/key layer over a black picture;
/// otherwise the daemon asks no ring and the tab shows "No picture"; `text` appends `T:<text>|K:<keys>` per call to
/// `<udid>.text`; `touch` appends `<phase> <x> <y>` (normalised, 6 decimals) per event to `<udid>.touch`; no `axSettings`:
/// the controls show the reason below), `button` ok,
/// `uiTree` (offered with `framebuffer`) the frontmost app "Shop" with one button "Buy" (x 0.2...0.8, y from
/// `<udid>.tree-y`, default 0.3, 0.1 high),
/// `rotate` landscapeRight/90, `fold` records the last angle in `<home>/fake-sim/<udid>.fold` and echoes it with the
/// lit screen (`cover` below 20°, else `inner`: the worker's close threshold), `foldStatus` echoes the current angle and
/// screen (180, inner at start), `ringStart` ok:false (a ring when framebuffer is enabled), `ringStop` ok, everything else ok:false "unknown op".
enum FixtureSimulator {
    /// "iPhone 17 Pro", Booted.
    static let booted = "6F1D2B3A-0000-4000-8000-0000000000B1"
    /// "iPad Air", Shutdown.
    static let off = "6F1D2B3A-0000-4000-8000-0000000000B2"
    /// "iPhone Duo", Booted: the worker advertises fold for it.
    static let duo = "6F1D2B3A-0000-4000-8000-0000000000B3"
    /// The worker's `reason.axSettings` (the controls' Accessibility section shows it).
    static let axReason = "Needs Xcode and the iOS Simulator SDK (UI test)"

    /// A 1×1 PNG (the screenshot every `io … screenshot` writes).
    static let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    static func stateDirectory(in home: URL) -> URL { home.appending(path: "fake-sim", directoryHint: .isDirectory) }

    /// The fake device types (`deviceTypeIdentifier` in `list devices -j`): iPhone 17 Pro and iPhone Duo have bundles in
    /// `typesRoot` (so the daemon resolves frames), the iPad's has none (no frame: the fallback bezel).
    static let phoneType = "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
    static let duoType = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
    static let padType = "com.apple.CoreSimulator.SimDeviceType.iPad-Air-UITest"

    /// The fixture DeviceKit chrome dir (DEBUG `PERCOLATOR_DEVICE_CHROME_ROOT`, #351).
    static func chromeRoot(in home: URL) -> URL { home.appending(path: "fake-chrome", directoryHint: .isDirectory) }
    /// The fixture CoreSimulator device types dir (DEBUG `PERCOLATOR_DEVICE_TYPES_ROOT`, #351).
    static func typesRoot(in home: URL) -> URL { home.appending(path: "fake-device-types", directoryHint: .isDirectory) }

    /// Unlike the Mac's, the scripts are written ONCE per harness root (`writeShared`) and linked into each fixture home
    /// (`link`): a fresh executable per test is a Gatekeeper scan each (root AGENTS.md). They find their state from the
    /// path they were run by (`${0:h}/fake-sim`: the link's home), never a baked-in path.
    static func writeShared(into directory: URL) throws -> (simctl: URL, worker: URL) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let simctl = directory.appending(path: "fake-simctl")
        let worker = directory.appending(path: "fake-sim-worker")
        for (url, script) in [(simctl, simctlScript()), (worker, workerScript())] {
            if (try? String(contentsOf: url, encoding: .utf8)) == script { continue }
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return (simctl, worker)
    }

    /// Links `shared`'s scripts into `home` (`fake-simctl`, `fake-sim-worker`), creates the state directory and the
    /// frame fixture (`writeChrome`).
    static func link(into home: URL, shared: (simctl: URL, worker: URL)) throws -> (simctl: URL, worker: URL) {
        try FileManager.default.createDirectory(at: stateDirectory(in: home), withIntermediateDirectories: true)
        try writeChrome(into: home)
        let simctl = home.appending(path: "fake-simctl")
        let worker = home.appending(path: "fake-sim-worker")
        try FileManager.default.createSymbolicLink(at: simctl, withDestinationURL: shared.simctl)
        try FileManager.default.createSymbolicLink(at: worker, withDestinationURL: shared.worker)
        return (simctl, worker)
    }

    private static func simctlScript() -> String {
        """
        #!/bin/zsh -f
        dir="${0:h}/fake-sim"
        value() { if [[ -r "$dir/$1.$2" ]]; then print -r -- "$(<"$dir/$1.$2")"; else print -r -- "$3"; fi }
        device() { print -rn -- "{\\"udid\\":\\"$1\\",\\"name\\":\\"$2\\",\\"state\\":\\"$(value $1 state $3)\\",\\"isAvailable\\":true,\\"deviceTypeIdentifier\\":\\"$4\\"}"; }
        case "$1" in
          list)
            print -rn -- '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":['
            device '\(booted)' 'iPhone 17 Pro' Booted '\(phoneType)'
            print -rn -- ','
            device '\(off)' 'iPad Air' Shutdown '\(padType)'
            print -rn -- ','
            device '\(duo)' 'iPhone Duo' Booted '\(duoType)'
            print -r -- ']}}'
            ;;
          boot) print -r -- Booted > "$dir/$2.state" ;;
          shutdown) print -r -- Shutdown > "$dir/$2.state" ;;
          erase) : > "$dir/$2.erased" ;;
          ui)
            case "$3" in
              appearance) default=light ;;
              content_size) default=large ;;
              increase_contrast) default=disabled ;;
              *) print -u2 -r -- "unsupported"; exit 1 ;;
            esac
            if (( $# >= 4 )); then print -r -- "$4" > "$dir/$2.$3"; else value "$2" "$3" "$default"; fi
            ;;
          location) ;;
          spawn) print -r -- $'40001\\t0\\tUIKitApplication:com.example.game[ab12][rb-legacy]' ;;
          io)
            if [[ "$3" != screenshot ]]; then print -u2 -r -- "unsupported"; exit 1; fi
            if [[ -e "$dir/$2.largeshot" && -r "$dir/large.png" ]]; then /bin/cp "$dir/large.png" "${@[-1]}"
            else print -rn -- '\(pngBase64)' | /usr/bin/base64 -D > "${@[-1]}"; fi
            ;;
          *) print -u2 -r -- "unsupported"; exit 1 ;;
        esac
        exit 0
        """
    }

    private static func workerScript() -> String {
        """
        #!/bin/zsh -f
        dir="${0:h}/fake-sim"
        udid="$1"
        angle=180.000
        screen=inner
        caps="hid,rotation,keyboard"
        [[ "$udid" == '\(duo)' ]] && caps="$caps,fold"
        [[ -e "$dir/$udid.framebuffer" ]] && caps="$caps,framebuffer,accessibility"
        while IFS= read -r line; do
          id=${${line#*\\"id\\":}%%[,\\}]*}
          op=${${line#*\\"op\\":\\"}%%\\"*}
          case "$op" in
            hello) print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"capabilities\\":\\"$caps\\",\\"reason.axSettings\\":\\"\(axReason)\\"}}" ;;
            fold)
              angle=${${line#*\\"angle\\":\\"}%%\\"*}
              print -r -- "$angle" > "$dir/$udid.fold"
              screen=inner; (( angle < 20 )) && screen=cover
              print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"angle\\":\\"$angle\\",\\"screen\\":\\"$screen\\",\\"degrees\\":\\"0\\"}}" ;;
            foldStatus) print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"angle\\":\\"$angle\\",\\"screen\\":\\"$screen\\",\\"degrees\\":\\"0\\"}}" ;;
            button|ringStop) print -r -- "{\\"id\\":$id,\\"ok\\":true}" ;;
            touch)
              ph=${${line#*\\"phase\\":\\"}%%\\"*}
              tx=${${line#*\\"x\\":\\"}%%\\"*}
              ty=${${line#*\\"y\\":\\"}%%\\"*}
              print -r -- "$ph $tx $ty" >> "$dir/$udid.touch"
              print -r -- "{\\"id\\":$id,\\"ok\\":true}" ;;
            uiTree)
              [[ -r "$dir/$udid.tree-y" ]] && y="$(<"$dir/$udid.tree-y")" || y=0.3
              items='[{\\"role\\":\\"Button\\",\\"label\\":\\"Buy\\",\\"identifier\\":\\"buy\\",\\"x\\":0.2,\\"y\\":'$y',\\"w\\":0.6,\\"h\\":0.1,\\"enabled\\":true}]'
              print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"width\\":\\"390\\",\\"height\\":\\"844\\",\\"app\\":\\"Shop\\",\\"elements\\":\\"$items\\"}}" ;;
            rotate) print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"orientation\\":\\"landscapeRight\\",\\"degrees\\":\\"90\\"}}" ;;
            text)
              t=""; k=""
              [[ "$line" == *\\"text\\":\\"* ]] && t=${${line#*\\"text\\":\\"}%%\\"*}
              [[ "$line" == *\\"keys\\":\\"* ]] && k=${${line#*\\"keys\\":\\"}%%\\"*}
              print -r -- "T:$t|K:$k" >> "$dir/$udid.text"
              print -r -- "{\\"id\\":$id,\\"ok\\":true}" ;;
            ringStart)
              if [[ -e "$dir/$udid.framebuffer" ]]; then
                print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"name\\":\\"/percolator-fake-ring\\",\\"width\\":\\"390\\",\\"height\\":\\"844\\",\\"orientationDegrees\\":\\"0\\",\\"epoch\\":\\"1\\"}}"
              else
                print -r -- "{\\"id\\":$id,\\"ok\\":false,\\"message\\":\\"framebuffer unavailable: fake\\"}"
              fi ;;
            *) print -r -- "{\\"id\\":$id,\\"ok\\":false,\\"message\\":\\"unknown op\\"}" ;;
          esac
        done
        """
    }
}

// MARK: Device frames (#351)

extension FixtureSimulator {
    /// A minimal Xcode-shaped chrome + device type fixture (as Core's `DeviceChromeFixture`; formats in
    /// `docs/internals/simulators.md`): chromes `uiphone` (iPhone 17 Pro, one display 1170x2532 px @3 = the fake ring's
    /// 390x844 pt), `uicover` + `uiinner` (the Duo's cover 1398x2034 and inner 2007x2853 @3); each a 120x220 pt composite,
    /// bezel 10, padding 5 left/right, a `power` button on the right. The iPad's type has no bundle (no frame).
    static func writeChrome(into home: URL) throws {
        let chromes = chromeRoot(in: home)
        for chrome in ["uiphone", "uicover", "uiinner"] {
            let resources = chromes.appending(path: "\(chrome).devicechrome/Contents/Resources", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try Data(chromeManifest(chrome).utf8).write(to: resources.appending(path: "chrome.json"))
            try pdf(width: 120, height: 220).write(to: resources.appending(path: "Composite.pdf"))
            try pdf(width: 6, height: 60).write(to: resources.appending(path: "Power.pdf"))
        }
        let types = typesRoot(in: home)
        try writeType("iPhone 17 Pro", id: phoneType, in: types, displays: [
            display(chrome: "uiphone", width: 1170, height: 2532, radius: 55),
        ])
        try writeType("iPhone Duo", id: duoType, in: types, displays: [
            display(chrome: "uicover", width: 1398, height: 2034, radius: 40),
            display(chrome: "uiinner", width: 2007, height: 2853, radius: 55),
        ])
    }

    private static func writeType(_ name: String, id: String, in types: URL, displays: [[String: Any]]) throws {
        let contents = types.appending(path: "\(name).simdevicetype/Contents", directoryHint: .isDirectory)
        let resources = contents.appending(path: "Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try plist(["CFBundleIdentifier": id, "CFBundleName": name], to: contents.appending(path: "Info.plist"))
        try plist(["chromeIdentifier": "com.apple.dt.devicekit.chrome.uiphone", "modelIdentifier": "UITest1,1"],
                  to: resources.appending(path: "profile.plist"))
        try plist(["capabilities": ["displays": displays]], to: resources.appending(path: "capabilities.plist"))
    }

    private static func display(chrome: String, width: Int, height: Int, radius: Int) -> [String: Any] {
        [
            "displayType": "integrated", "chromeIdentifier": "com.apple.dt.devicekit.chrome.\(chrome)",
            "width": width, "height": height, "scale": 3,
            "cornerRadiusUL": radius, "cornerRadiusUR": radius, "cornerRadiusLL": radius, "cornerRadiusLR": radius,
        ]
    }

    private static func plist(_ value: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: url)
    }

    private static func chromeManifest(_ chrome: String) -> String {
        """
        {
          "identifier": "com.apple.dt.devicekit.chrome.\(chrome)",
          "images": {
            "composite": "Composite", "screen": "Screen",
            "sizing": { "leftWidth": 10, "rightWidth": 10, "topHeight": 10, "bottomHeight": 10 },
            "devicePadding": { "top": 0, "left": 5, "bottom": 0, "right": 5 }
          },
          "paths": { "simpleOutsideBorder": { "cornerRadiusX": 30, "cornerRadiusY": 30 } },
          "inputs": [
            { "name": "power", "image": "Power", "anchor": "right", "align": "leading", "onTop": false,
              "offsets": { "normal": { "x": -2, "y": 120 } } }
          ]
        }
        """
    }

    /// A one-page PDF of `width`x`height` points: dark grey with a black inset.
    private static func pdf(width: Double, height: Double) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0.25, alpha: 1))
        context.fill(box)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(box.insetBy(dx: min(4, width / 4), dy: min(4, height / 4)))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
