import Foundation
import PercolatorProtocol
import Synchronization

/// Panel pictures (#1427, ADR 0052): the process's one drawer of `panel.render` asks. The Mac app installs it at launch
/// (its menu bar helper and iOS never do); every connection's hello then says `drawsPanels` and its `DaemonClient` answers
/// each `panel.render` with `panel.render.answer`. A connection that is asked without a drawer answers an error.
public enum PanelPictures {
    /// Draws one ask inertly and answers it: the PNG or why not, with the ask's token.
    public typealias Draw = @Sendable (PanelRender) async -> PanelRenderAnswerParams

    private static let installed = Mutex<Draw?>(nil)

    /// Sets (or with nil clears) the drawer for connections made from now on and asks still to come.
    public static func install(_ draw: Draw?) {
        installed.withLock { $0 = draw }
    }

    /// The installed drawer, if any.
    public static var draw: Draw? { installed.withLock { $0 } }

    static let noDrawer = "This client doesn't draw panels"
    /// The answer to a `panel.render` this build can't decode (a newer daemon's appearance or tree).
    static let unreadable = "This Mac app can't read that picture request; update Percolator on it"
}

extension DaemonClient {
    func setPanelDrawer(_ draw: PanelPictures.Draw?) { panelDrawer = draw }

    /// `Hello.drawsPanels` for this client saying hello as `kind`: true only for a Mac with a drawer.
    func drawsPanels(_ kind: ClientKind) -> Bool? {
        kind == .mac && panelDrawer != nil ? true : nil
    }

    /// A frame `Envelope` couldn't decode: an undecodable response still fails its request rather than leave it
    /// hanging, and a `panel.render` this build can't read is answered with an error (the daemon would wait it out).
    func receiveUndecodable(_ frame: Frame) {
        if let header = EnvelopeHeader(frame: frame), header.type == "res", let id = header.id {
            fail(id, with: ClientError.unexpectedResponse)
        } else if let token = PanelRender.token(inUndecodable: frame) {
            // Answered at once, so the daemon reports it instead of waiting out its timeout.
            let answer = PanelRenderAnswerParams(token: token, error: PanelPictures.unreadable)
            Task { [weak self] in _ = try? await self?.request(.panelRenderAnswer(answer)) }
        }
    }

    /// A `panel.render` push: draws it off the client and answers. The answer's failure (closed connection) is the
    /// daemon's to notice: it fails the ask when the connection ends.
    func answerPanelRender(_ render: PanelRender) {
        let draw = panelDrawer
        Task { [weak self] in
            let answer = await draw?(render) ?? PanelRenderAnswerParams(token: render.token, error: PanelPictures.noDrawer)
            _ = try? await self?.request(.panelRenderAnswer(answer))
        }
    }
}
