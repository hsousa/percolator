import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ApplicationServices

// pbhtool windows <pid>        -> number of windows owned by pid (all, incl. off-screen)
// pbhtool click <x> <y>        -> `input` args (JSON object, one per line) of a left mouse down and up at pane x,y
// pbhtool key <a-z text>       -> `input` args of a key down (with its `insert` call, as the viewer records) + up per letter
// pbhtool scroll <x> <y> <dy>  -> `input` args of one precise scroll (phase begin) at pane x,y
// pbhtool bounds <pid>         -> one JSON object per window of pid: CG global bounds (top-left), alpha, sharing, onscreen
// pbhtool displays             -> one JSON object per active display: CG global bounds
// pbhtool ax <pid>             -> AX windows of pid (a number), or "untrusted" without Accessibility permission
func emit(_ args: [String: String]) {
    let data = try! JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}

func emitAny(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}

let letters: [Character: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
    "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
    "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
    "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
    "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
]

let args = CommandLine.arguments
if args.count >= 3, args[1] == "windows", let pid = Int(args[2]) {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
    print(mine.count)
} else if args.count >= 4, args[1] == "click" {
    for phase in ["down", "up"] {
        emit(["type": "mouse", "phase": phase, "button": "left", "x": args[2], "y": args[3], "clicks": "1"])
    }
} else if args.count >= 3, args[1] == "key" {
    for ch in args[2] {
        guard let code = letters[ch] else { exit(2) }
        let s = String(ch)
        let insert = "[{\"op\":\"insert\",\"s\":\"\(s)\",\"r\":[-1,0]}]"
        emit(["type": "key", "phase": "down", "code": String(code), "chars": s, "charsIgnoring": s, "calls": insert])
        emit(["type": "key", "phase": "up", "code": String(code), "chars": s, "charsIgnoring": s])
    }
} else if args.count >= 5, args[1] == "scroll" {
    emit(["type": "scroll", "x": args[2], "y": args[3], "dx": "0", "dy": args[4], "precise": "true", "phase": "begin"])
} else if args.count >= 3, args[1] == "bounds", let pid = Int(args[2]) {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list where (window[kCGWindowOwnerPID as String] as? Int) == pid {
        let b = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
        emitAny(["x": b["X"] ?? 0, "y": b["Y"] ?? 0, "w": b["Width"] ?? 0, "h": b["Height"] ?? 0,
                 "alpha": window[kCGWindowAlpha as String] ?? 1, "sharing": window[kCGWindowSharingState as String] ?? -1,
                 "onscreen": window[kCGWindowIsOnscreen as String] ?? false])
    }
} else if args.count >= 2, args[1] == "displays" {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &count)
    for id in ids.prefix(Int(count)) {
        let b = CGDisplayBounds(id)
        emitAny(["x": b.origin.x, "y": b.origin.y, "w": b.size.width, "h": b.size.height])
    }
} else if args.count >= 3, args[1] == "ax", let pid = Int32(args[2]) {
    guard AXIsProcessTrusted() else {
        print("untrusted")
        exit(0)
    }
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
    print(status == .success ? ((value as? [AXUIElement])?.count ?? 0) : 0)
} else {
    exit(2)
}
