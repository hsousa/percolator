import PercolatorProtocol
import SwiftUI

/// The icon editor's emoji (#1583): common ones, search by Unicode name (English) over all of them, and whatever emoji is
/// typed, so sequences (flags, skin tones, professions) come from the system's own picker or keyboard. Pure.
public enum EmojiCatalog {
    /// Common ones for projects and spaces (each is one emoji and drawn in colour: a test).
    public static let common: [String] = """
    🚀 🏡 🏢 💼 🧪 📦 🔧 🔨 🛠️ ⚙️ 🧰 🧱 🏗️ 💻 🖥️ 📱 ⌨️ 🖨️ 💾 💿 🔌 🔋 📡 🛰️ 🤖 👾 🎮 🕹️ 🧩 🎲 🎯 🏆 🥇 🎨 🖌️ ✏️ 📝 📐 📏 📎 📌 📍 📚 📖 📓 📰 🗂️ 📁 \
    📅 📊 📈 📉 📋 ✅ 🔍 💡 🔦 🔑 🔒 🛡️ 🔔 📣 💬 📨 📬 🌐 🌍 🗺️ 🧭 ⛺ 🏔️ 🌋 🏝️ 🌊 🌈 ☀️ 🌙 ⭐ ✨ ⚡ 🔥 ❄️ ☁️ 💧 🌱 🌿 🌳 🌵 🌸 🌻 🍀 🍄 🍎 🍋 🍓 🥑 🌶️ 🥕 🍞 🍕 \
    🍔 🍜 🍣 🍰 🍪 🍩 ☕ 🍵 🍺 🍷 🐶 🐱 🐭 🐰 🦊 🐻 🐼 🐨 🦁 🐸 🐵 🐔 🐧 🦉 🦄 🐝 🐛 🦋 🐌 🐞 🐢 🐍 🐙 🦀 🐳 🐬 🦈 🐘 🦕 🐾 🎵 🎧 🎸 🎹 🎤 🎬 📷 📺 🎁 🎈 🎉 \
    🛒 🛍️ 💰 💳 💎 🏦 🏥 🏫 🏠 🏭 🏰 🚗 🚕 🚌 🚲 🚂 ✈️ ⛵ 🚁 🛸 ⚓ ⏰ ⏳ 🧠 👀 👋 👍 💪 🙌 🤝 🧑‍💻 👻 💀 🎃 👑 🎓 🧵 👕 👟 🕶️ 🩺 💊 🧬 🔬 🔭 ⚽ 🏀 🎾 🏃 🧘 ❤️ 💛 💚 💙 💜 🖤 ♻️ 🏁 🚩 🚧 ⚠️ 🛑 🧹 🗑️
    """.split(separator: " ").map(String.init)

    /// Every single-character emoji with its Unicode name in lowercase, in code point order. Skin tones, digits and flag
    /// halves aren't icons.
    static let named: [(emoji: String, name: String)] = (UInt32(0xA9)...0x1FAFF).compactMap { value in
        guard let scalar = Unicode.Scalar(value), scalar.properties.isEmoji, !scalar.properties.isEmojiModifier,
              let name = scalar.properties.name, let emoji = EmojiRule.normalized(String(Character(scalar))) else { return nil }
        return (emoji, name.lowercased())
    }

    private static let names: [String: String] = Dictionary(named.map { ($0.emoji, $0.name) }) { first, _ in first }

    /// The emoji in words: its Unicode name, for a sequence its first character's.
    public static func name(of emoji: String) -> String {
        names[emoji] ?? emoji.unicodeScalars.first?.properties.name?.lowercased() ?? emoji
    }

    /// Blank: the common ones. An emoji: that one. Else those whose name has a word starting with each typed word, names
    /// starting with the first one ahead.
    public static func search(_ query: String) -> [String] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard let first = words.first else { return common }
        if let typed = EmojiRule.normalized(query) { return [typed] }
        let found = named.filter { entry in
            let parts = entry.name.split { $0 == " " || $0 == "-" }
            return words.allSatisfy { word in parts.contains { $0.hasPrefix(word) } }
        }
        return (found.filter { $0.name.hasPrefix(first) } + found.filter { !$0.name.hasPrefix(first) }).map(\.emoji)
    }
}

/// A search field over the emoji; a click or typing one calls `onPick`. Ids: `icon-picker-search`,
/// `icon-picker-emoji-<emoji>`.
public struct EmojiGrid: View {
    private let current: String?
    private let tint: Color
    private let onPick: (String) -> Void
    @State private var query = ""

    public init(current: String?, tint: Color = .accentColor, onPick: @escaping (String) -> Void) {
        self.current = current
        self.tint = tint
        self.onPick = onPick
    }

    public var body: some View {
        let shown = EmojiCatalog.search(query)
        IconGrid(
            items: shown, current: current, tint: tint, prompt: Text("Search, or type any emoji", bundle: #bundle),
            idPrefix: "icon-picker-emoji-", label: EmojiCatalog.name(of:),
            empty: (Text("No emoji found", bundle: #bundle), "icon-picker-no-emoji"), query: $query, onPick: onPick
        ) { Text(verbatim: $0).font(.title2) }
        .onChange(of: query) { _, typed in
            if let emoji = EmojiRule.normalized(typed), emoji != current { onPick(emoji) }
        }
    }
}
