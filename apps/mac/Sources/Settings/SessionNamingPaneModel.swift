import Foundation
import PercolatorProtocol

/// What Settings > Session naming shows for the picked host, and the one place that maps an edit to the allowlisted
/// `host.setSetting` key and value. The checks mirror the daemon's (it keeps the final say and its message is shown when
/// it refuses), so the pane refuses obvious mistakes before sending. Nil settings = the host hasn't sent them yet.
struct SessionNamingPaneModel: Equatable {
    /// A model the daemon understands by name (matched trimmed and case-insensitively). These are never removed, only
    /// switched on or off.
    enum BuiltIn: String, CaseIterable, Equatable {
        case apple, cheapest

        init?(matching raw: String) {
            self.init(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        /// `session-naming-builtin-<name>`.
        var toggleID: String { "session-naming-builtin-\(rawValue)" }

        var subtitle: String {
            switch self {
            case .apple: String(localized: "Apple's on-device model. Needs Apple Intelligence; prompts never leave this Mac.")
            case .cheapest: String(localized: "The session's provider's small, fast model: Haiku on Claude, a Luna model on Codex.")
            }
        }
    }

    /// One displayed row. `index` is the display index: the host's list entries first (so for those it is also the index
    /// into the written list), then the disabled built-ins (apple before cheapest). Only enabled rows move.
    struct ModelRow: Identifiable, Equatable {
        let index: Int
        let name: String
        /// Set for `apple` / `cheapest`, enabled or not.
        let builtIn: BuiltIn?
        let isEnabled: Bool
        /// `apple` on a host that says the on-device model can't answer now (shown whether or not it is enabled).
        let isUnavailable: Bool
        let canMoveUp: Bool
        let canMoveDown: Bool
        /// Custom rows only, and never the last enabled entry.
        let canRemove: Bool
        var id: Int { index }
        /// `session-naming-model-<index>`; the row's buttons add `-up`, `-down` (remove is `session-naming-model-remove-<index>`).
        var accessibilityID: String { "session-naming-model-\(index)" }
    }

    enum Edit: Equatable {
        case setEnabled(Bool)
        /// A built-in on or off (on appends it to the enabled list, off drops it from the written list).
        case setBuiltIn(BuiltIn, enabled: Bool)
        /// A model id; a built-in's name (any case) enables that built-in instead.
        case addModel(String)
        case removeModel(Int)
        /// Swaps with the neighbour above (`up`) or below.
        case moveModel(Int, up: Bool)
        case setInstructions(String)
        case addReference(String)
        case removeReference(Int)
    }

    /// An edit refused before sending.
    enum Refusal: Error, Equatable {
        case loading, emptyModel, modelTooLong, modelControlCharacters, modelLeadingDash, duplicateModel, tooManyModels
        case lastModel, builtInNotRemovable, outOfBounds, instructionsTooLong, emptyReference, referenceNeedsID, referenceInvalid, tooManyReferences
        case duplicateReference

        /// The refused edit is the user's typed text: keep it (and the controls) as is instead of resetting to the host.
        var keepsDraft: Bool { self == .instructionsTooLong }

        var message: String {
            switch self {
            case .loading: String(localized: "The host hasn't sent its settings yet.")
            case .emptyModel: String(localized: "Enter a model name.")
            case .modelTooLong: String(localized: "A model name can be at most 128 bytes.")
            case .modelControlCharacters: String(localized: "A model name can't contain control characters.")
            case .modelLeadingDash: String(localized: "A model name can't start with a dash.")
            case .duplicateModel: String(localized: "That model is already in the list.")
            case .tooManyModels: String(localized: "Use at most 8 models.")
            case .lastModel: String(localized: "Keep at least one model turned on.")
            case .builtInNotRemovable: String(localized: "apple and cheapest can be turned off, not removed.")
            case .outOfBounds: String(localized: "That entry isn't there anymore.")
            case .instructionsTooLong: String(localized: "Instructions can be at most 4096 bytes.")
            case .emptyReference: String(localized: "Enter a pattern.")
            case .referenceNeedsID: String(localized: "The pattern needs a named group (?<id>…) that captures the reference.")
            case .referenceInvalid: String(localized: "That isn't a valid regular expression.")
            case .duplicateReference: String(localized: "That pattern is already in the list.")
            case .tooManyReferences: String(localized: "Use at most 16 reference patterns.")
            }
        }
    }

    typealias Write = (key: String, value: HostSettingValue)

    static let enabledKey = HostSettingKey.autoNameEnabled
    static let modelKey = HostSettingKey.autoNameModel
    static let instructionsKey = HostSettingKey.autoNameInstructions
    static let referencesKey = HostSettingKey.autoNameReferences

    static let maxModels = 8
    static let maxModelBytes = 128
    static let maxInstructionBytes = 4096
    static let maxReferences = 16
    static let appleUnavailableText = String(
        localized: "On-device naming isn't available on this host right now (Apple Intelligence off or the model not downloaded). It is skipped until it is."
    )

    let isLoading: Bool
    let enabled: Bool
    let models: [ModelRow]
    let instructions: String
    let references: [String]
    let showsAppleUnavailable: Bool

    private let modelNames: [String]

    init(settings: HostSettings?) {
        isLoading = settings == nil
        let autoName = settings?.autoName
        enabled = autoName?.enabled ?? true
        modelNames = autoName?.model ?? []
        instructions = autoName?.instructions ?? ""
        references = autoName?.references ?? []
        let appleOff = settings?.appleModelAvailable == false
        let names = modelNames
        let enabledBuiltIns = Set(names.compactMap { BuiltIn(matching: $0) })
        var rows = names.enumerated().map { index, name -> ModelRow in
            let builtIn = BuiltIn(matching: name)
            return ModelRow(
                index: index, name: builtIn?.rawValue ?? name, builtIn: builtIn, isEnabled: true,
                isUnavailable: appleOff && builtIn == .apple, canMoveUp: index > 0, canMoveDown: index < names.count - 1,
                canRemove: builtIn == nil && names.count > 1
            )
        }
        for builtIn in BuiltIn.allCases where !enabledBuiltIns.contains(builtIn) {
            rows.append(ModelRow(
                index: rows.count, name: builtIn.rawValue, builtIn: builtIn, isEnabled: false,
                isUnavailable: appleOff && builtIn == .apple, canMoveUp: false, canMoveDown: false, canRemove: false
            ))
        }
        models = settings == nil ? [] : rows
        showsAppleUnavailable = appleOff
    }

    var canAddModel: Bool { modelNames.count < Self.maxModels }
    var canAddReference: Bool { references.count < Self.maxReferences }

    /// The key and value that apply `edit`, or why it is refused.
    func write(for edit: Edit) throws -> Write {
        guard !isLoading else { throw Refusal.loading }
        switch edit {
        case .setEnabled(let on):
            return (Self.enabledKey, .bool(on))
        case .setBuiltIn(let builtIn, let on):
            return try setBuiltIn(builtIn, on)
        case .addModel(let raw):
            let name = try validModel(raw)
            if let builtIn = BuiltIn(matching: name) {
                guard !isEnabled(builtIn) else { throw Refusal.duplicateModel }
                return try setBuiltIn(builtIn, true)
            }
            guard !modelNames.contains(name) else { throw Refusal.duplicateModel }
            guard canAddModel else { throw Refusal.tooManyModels }
            return (Self.modelKey, .strings(modelNames + [name]))
        case .removeModel(let index):
            guard modelNames.indices.contains(index) else { throw Refusal.outOfBounds }
            guard BuiltIn(matching: modelNames[index]) == nil else { throw Refusal.builtInNotRemovable }
            guard modelNames.count > 1 else { throw Refusal.lastModel }
            var names = modelNames
            names.remove(at: index)
            return (Self.modelKey, .strings(names))
        case .moveModel(let index, let up):
            let target = up ? index - 1 : index + 1
            guard modelNames.indices.contains(index), modelNames.indices.contains(target) else { throw Refusal.outOfBounds }
            var names = modelNames
            names.swapAt(index, target)
            return (Self.modelKey, .strings(names))
        case .setInstructions(let raw):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.utf8.count <= Self.maxInstructionBytes else { throw Refusal.instructionsTooLong }
            return (Self.instructionsKey, text.isEmpty ? .unset : .string(text))
        case .addReference(let raw):
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else { throw Refusal.emptyReference }
            guard pattern.contains("(?<id>") else { throw Refusal.referenceNeedsID }
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { throw Refusal.referenceInvalid }
            guard !references.contains(pattern) else { throw Refusal.duplicateReference }
            guard canAddReference else { throw Refusal.tooManyReferences }
            return (Self.referencesKey, .strings(references + [pattern]))
        case .removeReference(let index):
            guard references.indices.contains(index) else { throw Refusal.outOfBounds }
            var patterns = references
            patterns.remove(at: index)
            return (Self.referencesKey, .strings(patterns))
        }
    }

    /// Why `edit` would be refused, nil when it would be sent.
    func refusal(for edit: Edit) -> Refusal? {
        do { _ = try write(for: edit) } catch { return error as? Refusal }
        return nil
    }

    private func isEnabled(_ builtIn: BuiltIn) -> Bool { modelNames.contains { BuiltIn(matching: $0) == builtIn } }

    private func setBuiltIn(_ builtIn: BuiltIn, _ on: Bool) throws -> Write {
        if on {
            if isEnabled(builtIn) { return (Self.modelKey, .strings(modelNames)) }
            guard canAddModel else { throw Refusal.tooManyModels }
            return (Self.modelKey, .strings(modelNames + [builtIn.rawValue]))
        }
        let names = modelNames.filter { BuiltIn(matching: $0) != builtIn }
        guard !names.isEmpty else { throw Refusal.lastModel }
        return (Self.modelKey, .strings(names))
    }

    private func validModel(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Refusal.emptyModel }
        guard name.utf8.count <= Self.maxModelBytes else { throw Refusal.modelTooLong }
        guard !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw Refusal.modelControlCharacters
        }
        guard !name.hasPrefix("-") else { throw Refusal.modelLeadingDash }
        return name
    }
}

/// A text field's draft against the value the host holds. Host events replace the field's text only when the user has
/// not changed it, so an unrelated `host.settings` event (or another client's edit of the same value) never clobbers
/// typing; the text is committed on submit or focus loss, and only when it differs from what the host holds.
struct TextDraft: Equatable {
    var text: String
    /// What the host last reported.
    private(set) var baseline: String

    init(_ value: String) {
        text = value
        baseline = value
    }

    var isDirty: Bool { text != baseline }

    /// The text to send, nil when it equals the host's value.
    var committable: String? { isDirty ? text : nil }

    /// The text was handed to the host: it is the baseline now, so it is not sent again (focus loss then disappear, or a
    /// rebuild after a refusal) and the host's echo of the same text leaves the field alone.
    mutating func markCommitted() { baseline = text }

    /// The host reports `value`. Unchanged = nothing happens; changed = the text follows unless the user is editing it.
    mutating func reseed(to value: String, isEditing: Bool) {
        guard value != baseline else { return }
        let touched = isDirty
        baseline = value
        if !(isEditing && touched) { text = value }
    }
}
