import Foundation
import PercolatorProtocol

/// A sent (or queued) message made from notes, as its card shows it (#1645, ADR 0069): the person's message, then the
/// notes under what they are on. Pure; drawn by `PromptNotesLayout`, hosted by `PromptNotesCardView`. Kinds of note only
/// differ in `init(_:pictures:)`: another (diff comments, #1157) fills the same sections. Everything but the message and
/// the notes' text may be the page's words: shown as plain text, never as a link or Markdown.
struct PromptNotesCard: Equatable, Sendable {
    /// One thing the agent got about a note, shown in its details.
    struct Detail: Equatable, Sendable {
        let name: String
        let text: String
    }

    struct Note: Equatable, Sendable {
        /// From 1, as in the prompt.
        let number: Int
        /// The person's words; "" when there are none.
        let text: String
        /// What the note is on ("Button “Sign up”"); nil: a kind this build doesn't know.
        let name: String?
        /// The number of the message's screenshot showing it, when it has one.
        let picture: Int?
        let details: [Detail]
    }

    /// Notes in a row on the same place.
    struct Section: Equatable, Sendable {
        /// The page's address, whole; nil: not known.
        let address: String?
        var notes: [Note]

        /// The address without its scheme and closing slash.
        var title: String? {
            guard let address else { return nil }
            var title = address
            for scheme in ["https://", "http://"] where title.hasPrefix(scheme) { title.removeFirst(scheme.count) }
            if title.hasSuffix("/") { title.removeLast() }
            return title.isEmpty ? address : title
        }
    }

    /// The longest words of an element shown in its name.
    static let maxNameWords = 60

    let message: String?
    let sections: [Section]

    /// `pictures`: the numbers of the attachments shown under the bubble.
    init(_ sent: PromptNotes, pictures: Set<Int>) {
        let trimmed = sent.message?.trimmingBlankLines ?? ""
        message = trimmed.isEmpty ? nil : trimmed
        var sections: [Section] = []
        for (index, note) in sent.notes.enumerated() {
            let address = note.view.flatMap { $0.url.isEmpty ? nil : $0.url }
            let shown = Note(
                number: index + 1, text: note.text.trimmingBlankLines, name: Self.name(of: note.target),
                picture: note.image.flatMap { pictures.contains($0) ? $0 : nil }, details: Self.details(of: note.target))
            if let last = sections.indices.last, sections[last].address == address {
                sections[last].notes.append(shown)
            } else {
                sections.append(Section(address: address, notes: [shown]))
            }
        }
        self.sections = sections
    }

    init?(message: UserMessage) {
        guard let notes = message.notes else { return nil }
        self.init(notes, pictures: Set(PromptAttachmentRow.items(message.attachments).map(\.number)))
    }

    var notes: [Note] { sections.flatMap(\.notes) }
    var hasDetails: Bool { notes.contains { !$0.details.isEmpty } }

    /// What the bubble reads as before its parts.
    var summary: String {
        let count = notes.count
        return count == 1 ? String(localized: "1 note", bundle: #bundle) : String(localized: "\(count) notes", bundle: #bundle)
    }

    /// Copy's text: the message, then each address over its numbered notes.
    var copyText: String {
        var blocks = [message].compactMap(\.self)
        for section in sections {
            blocks.append(([section.address].compactMap(\.self) + section.notes.map(Self.copyLine)).joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
    }

    private static func copyLine(_ note: Note) -> String {
        let words = [note.text, note.name.map { note.text.isEmpty ? $0 : "(\($0))" } ?? ""].filter { !$0.isEmpty }
        return (["\(note.number)."] + words).joined(separator: " ")
    }

    // MARK: Element names

    private static func name(of target: PromptNoteTarget) -> String? {
        guard case .element(let element) = target else { return nil }
        if element.isForeignFrame { return String(localized: "Frame of another site", bundle: #bundle) }
        let role = DeviceName.cleaned(element.role), tag = DeviceName.cleaned(element.tag)
        // A role is a word ("button"); without one the tag as written ("div").
        let kind = role.isEmpty ? tag : role.prefix(1).uppercased() + role.dropFirst()
        let label = DeviceName.cleaned(element.label)
        let words = label.isEmpty ? DeviceName.cleaned(element.text) : label
        guard !words.isEmpty else { return kind.isEmpty ? String(localized: "Element", bundle: #bundle) : kind }
        let quoted = "“" + words.prefix(maxNameWords) + (words.count > maxNameWords ? "…" : "") + "”"
        return kind.isEmpty ? quoted : "\(kind) \(quoted)"
    }

    private static func details(of target: PromptNoteTarget) -> [Detail] {
        guard case .element(let element) = target else { return [] }
        return [
            Detail(name: String(localized: "Selector", bundle: #bundle), text: element.selector.joined(separator: " >>> ")),
            Detail(name: String(localized: "HTML", bundle: #bundle), text: element.html),
            Detail(name: String(localized: "Styles", bundle: #bundle), text: element.styles.joined(separator: "; ")),
        ].filter { !$0.text.isEmpty }
    }
}

extension PromptNotesCard.Note {
    /// The line under the note's text: its element, then its screenshot's number as the tile's badge has it.
    var caption: String? {
        let parts = [name, picture.map { "#\($0)" }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Its number in a circle (SF Symbols has 0...50; a message holds `PromptNotes.maxNotes`).
    var symbol: String { "\(number).circle.fill" }

    var accessibilityLabel: String {
        let title = String(localized: "Note \(number)", bundle: #bundle)
        var label = name.map { "\(title), \($0)" } ?? title
        if !text.isEmpty { label += ": \(text)" }
        if let picture { label += ". " + String(localized: "Screenshot \(picture)", bundle: #bundle) }
        return label
    }
}

/// The card's expansion keys (`TranscriptRowState`), under the message's id: they carry over from queued to sent.
enum PromptNotesKeys {
    static let detailsSuffix = "#notes"
    static let messageSuffix = "#message"

    static func details(_ messageID: String) -> String { messageID + detailsSuffix }
    static func message(_ messageID: String) -> String { messageID + messageSuffix }

    static var showDetails: String { String(localized: "Show details", bundle: #bundle) }
    static var hideDetails: String { String(localized: "Hide details", bundle: #bundle) }
}
