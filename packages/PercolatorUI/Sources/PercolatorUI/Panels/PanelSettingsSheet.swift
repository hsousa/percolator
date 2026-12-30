import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel tab's settings (#1568, `panel-settings-sheet`), Mac and iOS: `PanelSettingsForm` over the panel as the tab's session
/// has it. Opened from the tab's menu or by the panel's own Configure button (`settings.open`); each change is written at once.
/// Done sends what is still typed in a field and stays open when it wasn't saved, to say why.
public struct PanelSettingsSheet: View {
    let model: PanelSettingsSheetModel
    let close: () -> Void
    @State private var failures = PanelSettingsFailures()
    @State private var drafts = PanelSettingsDrafts()

    public init(model: PanelSettingsSheetModel, close: @escaping () -> Void) {
        self.model = model
        self.close = close
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let message = failures.message {
                    Section {
                        Text(verbatim: message).foregroundStyle(.statusError).accessibilityIdentifier("panel-settings-sheet-error")
                    }
                }
                content
            }
            .formStyle(.grouped)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("panel-settings-sheet")
            .navigationTitle(loc("\(title) Settings"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: Self.donePlacement) {
                    Button(loc("Done")) { Task { if await drafts.finish(failures) { close() } } }.accessibilityIdentifier("panel-settings-sheet-done")
                }
            }
        }
        .environment(\.panelSettingsDrafts, drafts)
        #if os(iOS)
        .interactiveDismissDisabled(drafts.hasUnsaved)
        #else
        .frame(minWidth: 480, idealWidth: 540, minHeight: 400, idealHeight: 560)
        #endif
        .task { await model.load() }
    }

    /// Mac: Esc closes it, and Return stays the field's (a default button would close the sheet instead of saving the text).
    private static var donePlacement: ToolbarItemPlacement {
        #if os(macOS)
        .cancellationAction
        #else
        .confirmationAction
        #endif
    }

    private var title: String {
        if case .loaded(let info, _) = model.phase { PanelSettingsPresentation.title(of: info) } else { model.panel }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            Section { Text(loc("Loading…")).foregroundStyle(.secondary) }
        case .missing:
            Section { Text(loc("This panel isn't there anymore.")).foregroundStyle(.secondary) }
        case .failed(let error):
            Section { Text(verbatim: ErrorMessage.text(for: error)).foregroundStyle(.secondary) }
        case .loaded(let info, let settings):
            if let error = info.error {
                Section { Text(verbatim: error).foregroundStyle(.statusError) }
            }
            PanelSettingsForm(info: info, model: settings, store: model.store, tab: model.tabProps, editable: true, run: failures.run)
            PanelImageHostsSection(hosts: model.imageHosts, editable: true) { host in
                failures.run("image-host-\(host)") { [model] in try await model.removeImageHost(host) }
            }
        }
    }
}

/// The refusal shown for the writes of a page: the newest one still standing. Each setting's newest write decides its own, so a
/// change of another setting never hides why this one wasn't saved.
@MainActor @Observable
public final class PanelSettingsFailures {
    private struct Refusal {
        var setting: String
        var text: String
    }

    private var refusals: [Refusal] = []
    /// How many writes were refused so far.
    @ObservationIgnored private(set) var refused = 0
    @ObservationIgnored private var writes = 0
    @ObservationIgnored private var newest: [String: Int] = [:]
    @ObservationIgnored private var running: [Int: Task<Void, Never>] = [:]

    public init() {}

    public var message: String? { refusals.last?.text }

    public func run(_ setting: String, _ work: @escaping @MainActor () async throws -> Void) {
        writes += 1
        let mine = writes
        newest[setting] = mine
        running[mine] = Task {
            let refusal: String?
            do {
                try await work()
                refusal = nil
            } catch {
                refusal = ErrorMessage.text(for: error)
                refused += 1
            }
            running[mine] = nil
            guard mine == newest[setting] else { return }
            refusals.removeAll { $0.setting == setting }
            if let refusal { refusals.append(Refusal(setting: setting, text: refusal)) }
        }
    }

    /// Returns once every write sent so far is answered.
    func settle() async {
        for task in Array(running.values) { await task.value }
    }
}

/// The text fields of a settings sheet, so Done can send what is typed and stay open when it wasn't saved.
@MainActor @Observable
final class PanelSettingsDrafts {
    private struct Field {
        var text: () -> String
        /// Sends the text; false when it can't be the setting's value.
        var commit: () -> Bool
    }

    @ObservationIgnored private var fields: [UUID: Field] = [:]
    private var unsaved: Set<UUID> = []
    @ObservationIgnored private var keptOpenWith: [UUID: String]?

    /// Something typed isn't saved (iOS: a swipe doesn't drop it).
    var hasUnsaved: Bool { !unsaved.isEmpty }

    func add(_ id: UUID, text: @escaping () -> String, commit: @escaping () -> Bool) { fields[id] = Field(text: text, commit: commit) }

    func mark(_ id: UUID, unsaved isUnsaved: Bool) {
        if isUnsaved { unsaved.insert(id) } else { unsaved.remove(id) }
    }

    func remove(_ id: UUID) {
        fields[id] = nil
        unsaved.remove(id)
    }

    /// Whether the sheet may close: everything typed was saved. A second Done with the same text closes it all the same (an
    /// answer that never comes, a value the person gives up on).
    func finish(_ failures: PanelSettingsFailures) async -> Bool {
        let texts = fields.mapValues { $0.text() }
        guard texts != keptOpenWith else { return true }
        keptOpenWith = texts
        let refused = failures.refused
        let fits = fields.values.map { $0.commit() }.allSatisfy(\.self)
        await failures.settle()
        return fits && failures.refused == refused
    }
}

extension EnvironmentValues {
    /// Nil on the Settings pages: they save on leaving a field.
    @Entry var panelSettingsDrafts: PanelSettingsDrafts?
}

private func loc(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
