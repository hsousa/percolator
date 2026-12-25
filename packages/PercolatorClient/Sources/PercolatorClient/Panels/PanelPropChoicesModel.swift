import Foundation
import Observation
import PercolatorProtocol

/// The choices a panel's program lists for its props (#1569), for one shown settings form: asked when the form shows a prop that
/// has them, and again when a value it depends on changes. Per prop only the newest question's answer counts. Lives as long as
/// the form.
@MainActor @Observable
public final class PanelPropChoicesModel {
    public typealias Ask = @MainActor (
        _ panel: String, _ prop: String, _ values: [String: JSONValue], _ ask: PanelChoicesAsk
    ) async throws -> PanelChoices

    public enum State {
        case loading
        case loaded([PanelOption])
        /// Stays until `retry` or a value it depends on changes.
        case failed(Failure)
    }

    public enum Failure {
        /// The program failed, or printed something else.
        case run(PanelRunError)
        /// The project panel's folder isn't approved as it is now.
        case needsApproval
        case request(any Error)
    }

    /// What decides a prop's choices.
    private struct Question: Equatable {
        var panel: String
        /// Another program under the same name (customized, reset to bundled) lists its own.
        var source: PanelInfo.Source?
        var folder: String
        var dependsOn: [String: JSONValue]
    }

    /// By prop. None: it has no choices, the panel can't run (unapproved, broken), or the daemon is too old. A plain field then.
    public private(set) var states: [String: State] = [:]
    @ObservationIgnored private var asked: [String: Question] = [:]
    @ObservationIgnored private var generations: [String: Int] = [:]
    /// Names this form to the daemon, which ends the run a newer question replaces.
    @ObservationIgnored private let form = UUID().uuidString
    @ObservationIgnored private var panel = ""
    @ObservationIgnored private var values: [String: JSONValue] = [:]
    @ObservationIgnored private let ask: Ask

    public init(ask: @escaping Ask) {
        self.ask = ask
    }

    public convenience init(model: PanelSettingsModel) { self.init(ask: model.askChoices) }

    /// The form shows `rows` of `info`: asks what isn't asked yet for these values. Cheap to repeat.
    public func update(_ info: PanelInfo, rows: [PanelSettingsPresentation.PropRow]) {
        panel = info.name
        values = Dictionary(rows.map { ($0.id, $0.value) }) { first, _ in first }
        let canRun = !info.needsApproval && info.error == nil
        let questions = canRun ? rows.compactMap { row in
            row.prop.choices.map { choices in
                (row.id, Question(panel: info.name, source: info.source, folder: info.folder, dependsOn: values.filter { choices.dependsOn.contains($0.key) }))
            }
        } : []
        for prop in asked.keys where !questions.contains(where: { $0.0 == prop }) { drop(prop) }
        for (prop, question) in questions where asked[prop] != question {
            asked[prop] = question
            load(prop)
        }
    }

    /// Asks again, with the form's values now.
    public func retry(_ prop: String) {
        guard asked[prop] != nil else { return }
        load(prop)
    }

    private func drop(_ prop: String) {
        asked[prop] = nil
        states[prop] = nil
        generations[prop, default: 0] += 1
    }

    private func load(_ prop: String) {
        generations[prop, default: 0] += 1
        let mine = generations[prop, default: 0]
        let question = PanelChoicesAsk(form: form, number: mine)
        // The old choices go at once: they may be another value's.
        states[prop] = .loading
        Task { [weak self, ask, panel, values] in
            let state: State?
            do {
                state = Self.state(try await ask(panel, prop, values, question))
            } catch let error as ProtocolError where error.code == .unsupported {
                state = nil
            } catch {
                state = .failed(.request(error))
            }
            guard let self, generations[prop] == mine else { return }
            states[prop] = state
        }
    }

    private static func state(_ answer: PanelChoices) -> State {
        if let options = answer.options { return .loaded(options) }
        if answer.approval != nil { return .failed(.needsApproval) }
        if let error = answer.error { return .failed(.run(error)) }
        return .failed(.request(ClientError.unexpectedResponse))
    }
}
