import CoreGraphics
import Foundation

// pbhtool windows <pid>  -> number of windows owned by pid (all, incl. off-screen)
// pbhtool click          -> base64 CGEvent data of a left mouse down and up, one per line
let args = CommandLine.arguments
if args.count >= 3, args[1] == "windows", let pid = Int(args[2]) {
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
    print(mine.count)
} else if args.count >= 2, args[1] == "click" {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 50, y: 50), mouseButton: .left)!
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        print((e.data! as Data).base64EncodedString())
    }
} else {
    exit(2)
}
