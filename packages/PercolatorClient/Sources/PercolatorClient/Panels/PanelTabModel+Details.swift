import Foundation
import PercolatorProtocol

/// Details of rows and board cards (#1566, spec `docs/internals/panels.md` Detail). A lazy one is asked for when its row
/// or card is selected, once until Retry. Loaded, it stays shown when the program's next tree leaves it out, while it is
/// asked for again. Not when that tree brought another lazy item's detail: it answers another client's selection, and two
/// clients asking after each other's trees would never stop. Asking again is no click, so it goes as `reloadDetail` (the
/// answer's `then` never runs, ADR 0050); a daemon without it is never asked by itself.
extension PanelTabModel {
    /// The selected row's or card's loaded detail and its id. Kept whatever its `lazyDetail` says: a program may print it
    /// only while the detail is missing.
    struct KeptDetail: Equatable {
        let id: String
        let node: PanelNode
    }

    private struct Item {
        let id: String
        let node: PanelNode?
        let lazy: Bool
    }

    /// The row or card `id` in the tree.
    private func item(_ id: String) -> Item? { Self.items(in: tree).first { $0.id == id } }

    /// Every row or card of a list, table or board.
    private static func items(in tree: PanelTree?) -> [Item] {
        if let list = tree?.body.rowList { return list.allRows.map { Item(id: $0.id, node: $0.detail, lazy: $0.lazyDetail == true) } }
        return switch tree?.body {
        case .board(let board)?: board.columns.flatMap(\.cards).map { Item(id: $0.id, node: $0.detail, lazy: $0.lazyDetail == true) }
        default: []
        }
    }

    /// The details `tree` has that `previous` said were lazy and didn't have.
    static func detailsGained(by tree: PanelTree?, since previous: PanelTree?) -> Set<String> {
        let missing = Set(items(in: previous).filter { $0.lazy && $0.node == nil }.map(\.id))
        return missing.intersection(items(in: tree).filter { $0.node != nil }.map(\.id))
    }

    /// What a row's or card's detail shows; nil when it has none.
    public func shownDetail(of id: String) -> ShownDetail? {
        guard let item = item(id) else { return nil }
        if let node = item.node { return .node(node) }
        guard item.lazy else { return nil }
        if case .failed(let message)? = details[id] { return .failed(message) }
        if let keptDetail, keptDetail.id == id { return .node(keptDetail.node) }
        return .loading
    }

    /// What closing the detail of `id` does (#1660).
    public enum DetailClosing: Equatable, Sendable {
        /// Nothing typed would be lost.
        case now
        /// Its form holds typed values: the person is asked before they go.
        case asks(PanelForm)
        /// Its form's submit runs: it stays until the answer.
        case waits
    }

    public func detailClosing(of id: String) -> DetailClosing {
        guard let form = detailForm(of: id) else { return .now }
        if isSubmitting(form) { return .waits }
        return hasEdits(form) ? .asks(form) : .now
    }

    /// Esc closes the detail of `id`, but not while another form's field (a list header's) is typed in.
    public func escapeClosesDetail(of id: String) -> Bool {
        guard let editingForm else { return true }
        return detailForm(of: id).map(PanelFormKey.init) == editingForm
    }

    /// The form in the detail of `id`, also a kept one behind a failed reload: Retry brings its typed values back.
    func detailForm(of id: String) -> PanelForm? {
        if case .node(.form(let form))? = shownDetail(of: id) { return form }
        guard keptDetail?.id == id, case .form(let form)? = keptDetail?.node else { return nil }
        return form
    }

    public func retryDetail(row id: String) {
        details[id] = nil
        askDetail(id)
    }

    /// The selection changed: keeps the one selected detail, or asks for it.
    func askForSelectedDetail() {
        guard let id = keepSelectedDetail(), keptDetail == nil, details[id] == nil else { return }
        askDetail(id)
    }

    /// A new tree or a run's end: answered asks are settled, then the selected detail is kept or asked for again.
    func settleDetails(runEnded: Bool) {
        guard let view else { return }
        for (id, answeredAt) in detailsAnswered where !view.running && (runEnded || view.updatedAt != answeredAt) {
            detailsAnswered[id] = nil
            settleAsked(id)
        }
        for id in details.keys where item(id)?.node != nil { details[id] = nil }
        guard let id = keepSelectedDetail(), !view.running, details[id] == nil else { return }
        if keptDetail != nil, !detailsGained.isEmpty || !source.reloadsPanelDetails { return }
        reloadDetail(id)
    }

    /// Asks again for the selected lazy detail when the tree lacks it and nothing loads or failed.
    func reloadSelectedDetail() {
        guard let id = keepSelectedDetail(), details[id] == nil else { return }
        reloadDetail(id)
    }

    /// Nobody clicked: only a daemon that then runs nothing is asked, else the person's Retry does it.
    private func reloadDetail(_ id: String) {
        guard source.reloadsPanelDetails else {
            details[id] = .failed(Self.missingDetailMessage)
            return
        }
        askDetail(id, as: .reloadDetail(row: id))
    }

    /// Remembers the one selected row's or card's detail while the tree has it, and forgets another's. Its id when the
    /// tree leaves that detail out and says it is lazy.
    private func keepSelectedDetail() -> String? {
        guard selection.count == 1, let id = selection.first, let item = item(id), item.lazy || item.node != nil else {
            keptDetail = nil
            return nil
        }
        if let node = item.node {
            keptDetail = KeptDetail(id: id, node: node)
            return nil
        }
        if keptDetail?.id != id { keptDetail = nil }
        return id
    }

    private func askDetail(_ id: String, as input: PanelUserInput? = nil) {
        details[id] = .loading
        let sentAt = view?.updatedAt
        send(input ?? .detail(row: id)) { [weak self] error in
            guard let self, self.details[id] == .loading else { return }
            if let error {
                self.details[id] = .failed(Self.message(error))
            } else if self.treeArrived(since: sentAt) {
                // The daemon answers after the run: its tree is usually here already.
                self.settleAsked(id)
            } else {
                self.detailsAnswered[id] = sentAt
            }
        }
    }

    /// The tree an ask led to is here: failed when it still lacks the detail.
    private func settleAsked(_ id: String) {
        details[id] = item(id).map { $0.node == nil } == true ? .failed(Self.missingDetailMessage) : nil
    }
}
