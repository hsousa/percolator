import Foundation
import PercolatorProtocol

extension BrowserRemoteInput {
    /// Canonical host `remoteinput` args (#317; host `ParseRemoteInput` exact key sets, `units_tests.cc` `TestRemoteInput`:
    /// keep the rows of `BrowserRemoteInputHostTests` in sync). Numbers via `BrowserHostInput.decimal` (`-0` → `0`),
    /// `mods` in the `input` op's order (shift 1, control 2, option 4, command 8: the host converts to CDP), key
    /// `commands` `,`-joined. Call on a `validated()` value: nothing here clamps.
    func hostArgs() -> [String: String] {
        func number(_ value: Double) -> String { BrowserHostInput.decimal(value == 0 ? 0 : value) }
        switch self {
        case .mouse(let mouse):
            return ["type": "mouse", "phase": mouse.type.rawValue, "button": mouse.button.rawValue, "x": number(mouse.x),
                    "y": number(mouse.y), "clicks": String(mouse.clicks), "mods": String(mouse.modifiers)]
        case .wheel(let wheel):
            return ["type": "wheel", "x": number(wheel.x), "y": number(wheel.y), "dx": number(wheel.dx), "dy": number(wheel.dy),
                    "mods": String(wheel.modifiers)]
        case .key(let key):
            return ["type": "key", "phase": key.type.rawValue, "vk": String(key.vk), "code": key.code, "key": key.key,
                    "text": key.text, "mods": String(key.modifiers), "commands": key.commands.joined(separator: ",")]
        case .text(let text):
            return ["type": "text", "text": text]
        case .compose(let compose):
            return ["type": "compose", "text": compose.text, "start": String(compose.start), "end": String(compose.end)]
        case .copy:
            return ["type": "copy"]
        case .cut:
            return ["type": "cut"]
        }
    }

    /// Copy/cut answer the page's selection.
    var readsSelection: Bool {
        switch self {
        case .copy, .cut: true
        default: false
        }
    }

    /// = `BrowserHostInput.isHover` (#1678): a move with a button held is a drag.
    var isHover: Bool {
        if case .mouse(let mouse) = self { return mouse.type == .move && mouse.button == .none }
        return false
    }

    /// Driving the page takes it over from the agent like a local person's input; copy only reads the selection, a
    /// hover or a modifier key alone (#545, = `BrowserHostInput.takesOver`) drives nothing.
    var takesOver: Bool {
        switch self {
        case .copy: false
        case .mouse: !isHover
        case .key(let key): !key.isModifier
        default: true
        }
    }
}

extension BrowserHostRequest {
    static func remoteInput(tab: String, _ input: BrowserRemoteInput) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.remoteInput, tab: tab, args: input.hostArgs())
    }
}

extension BrowserSelection {
    /// The host's `result.text`, cut to `maxBytes` UTF-8 at a character boundary.
    init(hostText text: String) {
        guard text.utf8.count > Self.maxBytes else {
            self.init(text: text)
            return
        }
        var bytes = 0
        var end = text.startIndex
        for index in text.unicodeScalars.indices {
            let size = text.unicodeScalars[index].utf8.count
            guard bytes + size <= Self.maxBytes else { break }
            bytes += size
            end = text.unicodeScalars.index(after: index)
        }
        self.init(text: String(text.unicodeScalars[..<end]))
    }
}
