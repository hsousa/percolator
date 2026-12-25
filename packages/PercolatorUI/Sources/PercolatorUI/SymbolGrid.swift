import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The icon picker's symbol list: curated names, search, exact-name entry. Pure (the grid view below only draws it).
public enum SymbolCatalog {
    /// Common project symbols (every name is checked against `NSImage(systemSymbolName:)` by a test).
    public static let names: [String] = [
        "folder", "folder.fill", "tray.full", "archivebox", "shippingbox", "cube", "cube.transparent", "square.stack.3d.up",
        "doc", "doc.text", "doc.richtext", "book", "books.vertical", "bookmark", "newspaper", "note.text",
        "terminal", "apple.terminal", "chevron.left.forwardslash.chevron.right", "curlybraces", "number", "function", "command",
        "hammer", "wrench", "wrench.and.screwdriver", "screwdriver", "gearshape", "gearshape.2", "slider.horizontal.3",
        "cpu", "memorychip", "externaldrive", "internaldrive", "server.rack", "opticaldiscdrive", "desktopcomputer", "laptopcomputer",
        "iphone", "ipad", "applewatch", "tv", "visionpro", "display", "keyboard", "printer",
        "globe", "network", "wifi", "antenna.radiowaves.left.and.right", "cloud", "cloud.fill", "icloud", "link",
        "server.rack", "lock", "lock.shield", "key", "shield", "checkmark.shield", "eye", "faceid",
        "bolt", "bolt.fill", "flame", "drop", "leaf", "sparkles", "star", "star.fill",
        "heart", "heart.fill", "flag", "tag", "pin", "mappin", "map", "location",
        "paintbrush", "paintpalette", "pencil", "pencil.and.ruler", "ruler", "scissors", "wand.and.stars", "camera",
        "photo", "photo.on.rectangle", "film", "video", "music.note", "headphones", "mic", "speaker.wave.2",
        "gamecontroller", "puzzlepiece", "dice", "trophy", "medal", "target", "scope", "crown",
        "chart.bar", "chart.line.uptrend.xyaxis", "chart.pie", "waveform", "waveform.path.ecg", "gauge", "speedometer", "timer",
        "clock", "calendar", "alarm", "hourglass", "stopwatch", "bell", "envelope", "paperplane",
        "message", "bubble.left", "bubble.left.and.bubble.right", "phone", "person", "person.2", "person.3", "person.crop.circle",
        "building.2", "house", "storefront", "cart", "creditcard", "banknote", "dollarsign.circle", "bag",
        "airplane", "car", "bicycle", "bus", "tram", "ferry", "fuelpump", "figure.walk",
        "atom", "testtube.2", "flask", "brain", "ladybug", "ant", "hare",
        "tortoise", "pawprint", "fish", "bird", "moon", "sun.max", "cloud.rain", "snowflake",
        "mountain.2", "tree", "globe.americas", "sailboat", "lightbulb", "magnifyingglass", "wand.and.rays", "square.grid.2x2",
        "cube.box", "rectangle.stack", "list.bullet", "checklist", "square.and.pencil", "tray.and.arrow.down", "arrow.triangle.branch",
        "arrow.triangle.merge", "arrow.triangle.2.circlepath", "point.3.connected.trianglepath.dotted", "app.badge", "app.dashed", "macwindow", "dock.rectangle",
        "qrcode", "barcode", "cross.case", "stethoscope", "pills", "bandage", "graduationcap", "backpack"
    ].reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }

    /// The names containing `query` (case-insensitive substring); all of them for a blank query.
    public static func filter(_ query: String) -> [String] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return names }
        return names.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    /// The typed name when it is a real SF Symbol not already in the curated list (so the grid can offer it).
    public static func exactEntry(_ query: String, isValid: (String) -> Bool = SymbolCatalog.isSystemSymbol) -> String? {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !names.contains(name), isValid(name) else { return nil }
        return name
    }

    public static func isSystemSymbol(_ name: String) -> Bool {
        #if canImport(AppKit)
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #else
        UIImage(systemName: name) != nil
        #endif
    }
}

/// A search field over the curated symbols; picking one calls `onPick`. Ids: `icon-picker-search`,
/// `icon-picker-symbol-<name>`.
public struct SymbolGrid: View {
    private let current: String?
    private let onPick: (String) -> Void
    @State private var query = ""
    #if os(iOS)
    /// A finger-sized cell that grows with the text size.
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 44
    #endif

    public init(current: String?, onPick: @escaping (String) -> Void) {
        self.current = current
        self.onPick = onPick
    }

    public var body: some View {
        let shown = (SymbolCatalog.exactEntry(query).map { [$0] } ?? []) + SymbolCatalog.filter(query)
        VStack(spacing: Spacing.m) {
            TextField("Search or type a symbol name", text: $query)
                .textFieldStyle(.roundedBorder)
                // Symbol names are lowercase, and no words.
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("icon-picker-search")
            #if os(iOS)
            // No scroll view of its own: the form around it scrolls.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: Spacing.xs)], spacing: Spacing.xs) {
                symbols(shown, size: cell)
            }
            #else
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: Spacing.s), count: 6), spacing: Spacing.s) {
                    symbols(shown, size: 30)
                }
            }
            .frame(height: 170)
            #endif
        }
    }

    private func symbols(_ names: [String], size: CGFloat) -> some View {
        ForEach(names, id: \.self) { name in
            Button { onPick(name) } label: {
                Image(systemName: name)
                    .frame(width: size, height: size)
                    .background(name == current ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(name == current ? .isSelected : [])
            .accessibilityIdentifier("icon-picker-symbol-\(name)")
        }
    }
}
