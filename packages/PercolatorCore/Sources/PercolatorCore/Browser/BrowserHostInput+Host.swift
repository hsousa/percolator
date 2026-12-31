import Foundation
import PercolatorProtocol

extension BrowserHostRequest {
    /// `input` op for a validated description. `id` is overwritten by the client when sending.
    public static func input(id: Int = 0, tab: String, _ input: BrowserHostInput) -> BrowserHostRequest {
        var request = BrowserHostRequest(op: BrowserHostOp.input, tab: tab, args: input.args())
        request.id = id
        return request
    }
}

extension BrowserHostKeyUnhandled {
    /// `nil` = not a `key.unhandled` event, a field missing, or a number that is not plain decimal digits.
    public init?(event: BrowserHostEvent) {
        guard event.event == BrowserHostEventName.keyUnhandled,
              let rawCode = event.data["code"], let rawMods = event.data["mods"], let chars = event.data["chars"],
              Self.isDigits(rawCode), Self.isDigits(rawMods),
              let code = UInt16(rawCode), let mods = UInt8(rawMods), mods <= BrowserHostInput.modsMask else { return nil }
        self.init(code: code, chars: chars, mods: mods)
    }

    private static func isDigits(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}

extension BrowserViewerKind {
    /// Largest |coordinate| a caret rect may carry (host `kMaxScreenCoord`).
    static let maxCoordinate = 1_000_000.0
    /// Largest status URL (host `kMaxUrlLength` with room for its clipping mark).
    static let maxStatusBytes = 16 << 10

    /// The viewer event for a host `cursor{type}`, `text{sel,marked,rect}` or `key.unhandled{code,chars,mods}` (#323),
    /// menu/file/permission/native.cancelled (#344); nil for any other event or a malformed payload (dropped, never forwarded).
    init?(hostEvent event: BrowserHostEvent) {
        switch event.event {
        case BrowserHostEventName.cursor:
            guard let raw = event.data["type"], (1...3).contains(raw.utf8.count), raw.utf8.allSatisfy(Self.isDigit),
                  let type = Int(raw), type <= 255 else { return nil }
            self = .cursor(type)
        case BrowserHostEventName.text:
            guard let sel = Self.range(event.data["sel"]), let marked = Self.range(event.data["marked"]),
                  let rect = Self.numbers(event.data["rect"]), rect[2] >= 0, rect[3] >= 0 else { return nil }
            self = .caret(BrowserCaret(x: rect[0], y: rect[1], w: rect[2], h: rect[3], sel: sel.range, marked: marked.range))
        case BrowserHostEventName.keyUnhandled:
            guard let key = BrowserHostKeyUnhandled(event: event), key.chars.utf8.count <= BrowserHostInput.maxCharsBytes else { return nil }
            self = .keyUnhandled(key)
        case BrowserHostEventName.status:
            guard let url = event.data["url"], url.utf8.count <= Self.maxStatusBytes else { return nil }
            self = .status(url)
        case BrowserHostEventName.swipe:
            guard let dir = event.data["dir"], let progress = event.data["progress"].flatMap(Double.init), (0...1).contains(progress)
            else { return nil }
            let direction = BrowserSwipe.Direction(rawValue: dir)
            guard direction != nil || dir.isEmpty else { return nil }
            self = .swipe(BrowserSwipe(direction: direction, progress: progress))
        case BrowserHostEventName.menu:
            guard let menu = Self.menu(event.data) else { return nil }
            self = .menu(menu)
        case BrowserHostEventName.file:
            guard let chooser = Self.fileChooser(event.data) else { return nil }
            self = .fileChooser(chooser)
        case BrowserHostEventName.permission:
            guard let permission = Self.permission(event.data) else { return nil }
            self = .permission(permission)
        case BrowserHostEventName.nativeCancelled:
            guard let id = Self.nativeID(event.data["id"]) else { return nil }
            self = .nativeCancelled(id)
        default:
            return nil
        }
    }

    /// A parsed host range: `range` nil = none (`-1,…`). nil result = malformed.
    private struct ParsedRange { let range: BrowserTextRange? }

    /// `"loc,len"`: loc digits or `-1`, len digits, each <= Int32.max.
    private static func range(_ text: String?) -> ParsedRange? {
        guard let text, text.utf8.count <= 32 else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let length = digits(parts[1]) else { return nil }
        if parts[0] == "-1" { return ParsedRange(range: nil) }
        guard let location = digits(parts[0]) else { return nil }
        return ParsedRange(range: BrowserTextRange(location: location, length: length))
    }

    private static func digits(_ text: Substring) -> Int? {
        guard (1...10).contains(text.utf8.count), text.utf8.allSatisfy(isDigit), let value = Int(text), value <= Int(Int32.max) else { return nil }
        return value
    }

    /// `"x,y,w,h"` (host `%.15g`): 4 finite numbers, |v| <= `maxCoordinate`.
    private static func numbers(_ text: String?) -> [Double]? {
        guard let text, text.utf8.count <= 4 * 64 + 3 else { return nil }
        let values = text.split(separator: ",", omittingEmptySubsequences: false).compactMap { Double($0) }
        guard values.count == 4, values.allSatisfy({ $0.isFinite && abs($0) <= maxCoordinate }) else { return nil }
        return values
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
}

extension BrowserHostRequest {
    /// `answer{id, index|paths|allow}` (#344) for an answer the daemon validated. Paths travel as JSON text.
    static func answer(tab: String, id: Int, _ answer: BrowserNativeAnswer) -> BrowserHostRequest {
        var args = ["id": String(id)]
        switch answer {
        case .index(let index):
            args["index"] = String(index)
        case .paths(let paths):
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            args["paths"] = String(decoding: (try? encoder.encode(paths)) ?? Data("[]".utf8), as: UTF8.self)
        case .allow(let allow):
            args["allow"] = allow ? "true" : "false"
        case .dismiss:
            args["dismiss"] = "true"
        }
        return BrowserHostRequest(op: BrowserHostOp.answer, tab: tab, args: args)
    }
}

extension BrowserViewerKind {
    /// Host limits (`native_ui.h`) with room for the host's "…" clipping marks. Past any of them the event is dropped.
    static let maxMenuItems = 500
    static let maxTitleBytes = 1024
    static let maxExtensions = 64
    static let maxKinds = 32
    static let maxOriginBytes = 16 << 10

    /// The request id a host native event carries: 1...Int.max, plain digits, no leading zero.
    static func nativeID(_ text: String?) -> Int? {
        guard let text, (1...19).contains(text.utf8.count), text.utf8.allSatisfy(isDigit), text.first != "0",
              let id = Int(text) else { return nil }
        return id
    }

    /// The id of a native request kind (menu, file chooser, permission); nil for the others.
    var nativeID: Int? {
        switch self {
        case .menu(let menu): menu.id
        case .fileChooser(let chooser): chooser.id
        case .permission(let permission): permission.id
        default: nil
        }
    }

    /// The menu item shape the host sends (`MenuItemsJson`). `copy` (#1228): Copy Link's text; malformed or empty = none.
    private struct HostMenuItem: Decodable {
        let cmd: Int
        let title: String
        let enabled: Bool
        let checked: Bool
        let sep: Bool
        let copy: String?

        private enum CodingKeys: String, CodingKey { case cmd, title, enabled, checked, sep, copy }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cmd = try container.decode(Int.self, forKey: .cmd)
            title = try container.decode(String.self, forKey: .title)
            enabled = try container.decode(Bool.self, forKey: .enabled)
            checked = try container.decode(Bool.self, forKey: .checked)
            sep = try container.decode(Bool.self, forKey: .sep)
            copy = (try? container.decodeIfPresent(String.self, forKey: .copy)).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private static func number(_ text: String?) -> Double? {
        guard let text, text.utf8.count <= 64, let value = Double(text), value.isFinite, abs(value) <= maxCoordinate else { return nil }
        return value
    }

    private static func json<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        guard let text, text.utf8.count <= 1 << 20 else { return nil }
        return try? JSONDecoder().decode(type, from: Data(text.utf8))
    }

    static func menu(_ data: [String: String]) -> BrowserMenu? {
        guard let id = nativeID(data["id"]), let kind = data["kind"].flatMap(BrowserMenuKind.init(rawValue:)),
              let x = number(data["x"]), let y = number(data["y"]),
              let raw = json([HostMenuItem].self, data["items"]), !raw.isEmpty, raw.count <= maxMenuItems,
              raw.allSatisfy({ $0.title.utf8.count <= maxTitleBytes }) else { return nil }
        var menu = BrowserMenu(id: id, kind: kind, x: x, y: y,
                               items: raw.map {
                                   BrowserMenuItem(title: $0.title, enabled: $0.enabled, checked: $0.checked, separator: $0.sep,
                                                   copy: kind == .context ? $0.copy : nil)
                               })
        guard kind == .select else { return menu }
        guard let w = number(data["w"]), let h = number(data["h"]), w >= 0, h >= 0 else { return nil }
        menu.w = w
        menu.h = h
        if let raw = data["font"] {
            guard let size = number(raw), (1...200).contains(size) else { return nil }
            menu.fontSize = size
        }
        if let raw = data["selected"] {
            guard (1...4).contains(raw.utf8.count), raw.utf8.allSatisfy(isDigit), let index = Int(raw), index < menu.items.count else { return nil }
            menu.selected = index
        }
        return menu
    }

    static func fileChooser(_ data: [String: String]) -> BrowserFileChooser? {
        guard let id = nativeID(data["id"]), let mode = data["mode"].flatMap(BrowserFileMode.init(rawValue:)),
              let extensions = json([String].self, data["exts"]), extensions.count <= maxExtensions,
              extensions.allSatisfy(isExtension) else { return nil }
        let title = data["title"], name = data["default"]
        guard (title?.utf8.count ?? 0) <= maxTitleBytes, (name?.utf8.count ?? 0) <= maxTitleBytes, name?.contains("/") != true else { return nil }
        return BrowserFileChooser(id: id, mode: mode, title: title, defaultName: name, extensions: extensions)
    }

    static func permission(_ data: [String: String]) -> BrowserPermission? {
        guard let id = nativeID(data["id"]), let origin = data["origin"], !origin.isEmpty, origin.utf8.count <= maxOriginBytes,
              let kinds = json([String].self, data["kinds"]), !kinds.isEmpty, kinds.count <= maxKinds,
              kinds.allSatisfy(isKindName) else { return nil }
        return BrowserPermission(id: id, origin: origin, kinds: kinds)
    }

    /// 1...16 of [a-z0-9+_-.], not starting with "." (host `NormalizeExtensions`).
    private static func isExtension(_ text: String) -> Bool {
        (1...16).contains(text.utf8.count) && text.first != "."
            && text.utf8.allSatisfy { isDigit($0) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2B || $0 == 0x5F || $0 == 0x2D || $0 == 0x2E }
    }

    /// 1...64 of [a-z-] (host `PromptPermissionKinds` names).
    private static func isKindName(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }
    }
}
