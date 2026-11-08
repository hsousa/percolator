import Foundation

/// Scripted stand-ins for `xcrun simctl` and `percolator-sim-worker` (`TestDaemon(simulators: true)` points the DEBUG
/// daemon at them through `PERCOLATOR_SIMCTL` / `PERCOLATOR_SIM_WORKER`), so a UI test drives the simulator tab with no
/// Xcode simulator at all. Both are `#!/bin/zsh -f` (no user startup files, builtins only but `base64`).
///
/// simctl state lives in `<home>/fake-sim/<udid>.<key>` (`state` Booted/Shutdown, `appearance`, `content_size`,
/// `increase_contrast`, `erased` marker, the worker's `fold`): `list devices -j` lists the three devices below on
/// "iOS 27.0", `boot`/`shutdown` write the state, `erase` touches `<udid>.erased`, `ui <udid> <key> [value]` reads
/// (defaults light / large / disabled) or writes, `location …` succeeds, `io … screenshot … <file>` writes a 1×1 PNG to
/// the last argument, anything else exits 1 "unsupported".
///
/// The worker (argument 1 = udid) answers `hello` with `hid,rotation,keyboard` (plus `fold` for the Duo; `framebuffer`
/// only when `<home>/fake-sim/<udid>.framebuffer` exists (`TestDaemon.enableFakeFramebuffer`, before the attach): then
/// `ringStart` names a ring that does not exist (390x844), so the surface mounts its touch/key layer over a black picture;
/// otherwise the daemon asks no ring and the tab shows "No picture"; `text` appends `T:<text>|K:<keys>` per call to
/// `<udid>.text`; no `axSettings`: the controls show the reason below), `button` ok,
/// `rotate` landscapeRight/90, `fold` records the last angle in `<home>/fake-sim/<udid>.fold` and echoes it, `foldStatus`
/// echoes the current angle (180 at start), `ringStart` ok:false (a ring when framebuffer is enabled), `ringStop` ok, everything else ok:false "unknown op".
enum FakeSimulator {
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

    /// Writes both scripts (0755) into `home` and creates the state directory.
    static func write(into home: URL) throws -> (simctl: URL, worker: URL) {
        let state = stateDirectory(in: home)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let simctl = home.appending(path: "fake-simctl")
        let worker = home.appending(path: "fake-sim-worker")
        try simctlScript(state: state.path).write(to: simctl, atomically: true, encoding: .utf8)
        try workerScript(state: state.path).write(to: worker, atomically: true, encoding: .utf8)
        for url in [simctl, worker] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return (simctl, worker)
    }

    private static func simctlScript(state: String) -> String {
        """
        #!/bin/zsh -f
        dir='\(state)'
        value() { if [[ -r "$dir/$1.$2" ]]; then print -r -- "$(<"$dir/$1.$2")"; else print -r -- "$3"; fi }
        device() { print -rn -- "{\\"udid\\":\\"$1\\",\\"name\\":\\"$2\\",\\"state\\":\\"$(value $1 state $3)\\",\\"isAvailable\\":true}"; }
        case "$1" in
          list)
            print -rn -- '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":['
            device '\(booted)' 'iPhone 17 Pro' Booted
            print -rn -- ','
            device '\(off)' 'iPad Air' Shutdown
            print -rn -- ','
            device '\(duo)' 'iPhone Duo' Booted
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
          io)
            if [[ "$3" != screenshot ]]; then print -u2 -r -- "unsupported"; exit 1; fi
            print -rn -- '\(pngBase64)' | /usr/bin/base64 -D > "${@[-1]}"
            ;;
          *) print -u2 -r -- "unsupported"; exit 1 ;;
        esac
        exit 0
        """
    }

    private static func workerScript(state: String) -> String {
        """
        #!/bin/zsh -f
        dir='\(state)'
        udid="$1"
        angle=180.000
        caps="hid,rotation,keyboard"
        [[ "$udid" == '\(duo)' ]] && caps="$caps,fold"
        [[ -e "$dir/$udid.framebuffer" ]] && caps="$caps,framebuffer"
        while IFS= read -r line; do
          id=${${line#*\\"id\\":}%%[,\\}]*}
          op=${${line#*\\"op\\":\\"}%%\\"*}
          case "$op" in
            hello) print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"capabilities\\":\\"$caps\\",\\"reason.axSettings\\":\\"\(axReason)\\"}}" ;;
            fold)
              angle=${${line#*\\"angle\\":\\"}%%\\"*}
              print -r -- "$angle" > "$dir/$udid.fold"
              print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"angle\\":\\"$angle\\",\\"screen\\":\\"inner\\",\\"degrees\\":\\"0\\"}}" ;;
            foldStatus) print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"angle\\":\\"$angle\\",\\"screen\\":\\"inner\\",\\"degrees\\":\\"0\\"}}" ;;
            button|ringStop) print -r -- "{\\"id\\":$id,\\"ok\\":true}" ;;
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
