import Foundation

extension Surface {
    /// Where a tab of this kind opens when nothing else decides (#666): the conversation and the session's own pages in
    /// main, terminals in bottom, everything that accompanies the transcript in side. Panels (ADR 0050) are pages of their
    /// own: main. A kind this peer doesn't know: main.
    public var defaultRegion: LayoutRegion {
        switch self {
        case .agent, .settings, .panel, .unknown: .main
        case .terminal: .bottom
        case .tasks, .diff, .files, .browser, .simulator, .preview: .side
        }
    }

    /// Another tab of the same multi-tab kind (browser, simulator, preview, panel): where the person keeps those, a new one joins.
    func isSibling(of other: Surface) -> Bool {
        switch (self, other) {
        case (.browser, .browser), (.simulator, .simulator), (.preview, .preview), (.panel, .panel): self != other
        default: false
        }
    }
}

extension SessionLayout {
    /// THE rule for where opening `surface` puts it (#666), for the daemon, the apps and the agent tools: an open tab stays
    /// where it is; else the `named` region (the caller's explicit choice; agent tools drop theirs first while siblings
    /// are open, `region(forAgentOpening:named:)`); else a new browser/simulator/preview/panel tab joins its siblings
    /// (`siblingRegion`); else the kind's `defaultRegion`.
    public func openingRegion(for surface: Surface, named: LayoutRegion? = nil) -> LayoutRegion {
        region(of: surface) ?? named ?? siblingRegion(for: surface) ?? surface.defaultRegion
    }

    /// Where the session keeps the other tabs of `surface`'s multi-tab kind: the default region if it holds some, else the
    /// first region that does; nil when none is open (or the kind has no siblings).
    public func siblingRegion(for surface: Surface) -> LayoutRegion? {
        let regions = LayoutRegion.allCases.filter { surfaces(in: $0).contains(where: surface.isSibling(of:)) }
        return regions.contains(surface.defaultRegion) ? surface.defaultRegion : regions.first
    }

    /// Where the tab of an agent added by another agent opens (#1620): beside the other added ones, where the person keeps
    /// those (side if it holds some), else side. `added`: those agents.
    func openingRegion(forAddedAgentBeside added: Set<AgentID>) -> LayoutRegion {
        let regions = LayoutRegion.allCases.filter { region in added.contains { surfaces(in: region).contains(.agent($0)) } }
        return regions.contains(.side) ? .side : regions.first ?? .side
    }

    /// The region an agent's open of the new tab `surface` should name (#666): none while the session already shows tabs
    /// of its kind, so the new one joins them where the person put them (an agent naming main every call kept pulling
    /// pages out of the side region); else what it named.
    public func region(forAgentOpening surface: Surface, named: LayoutRegion?) -> LayoutRegion? {
        siblingRegion(for: surface) == nil ? named : nil
    }
}

extension Session {
    /// Where `agent`'s tab opens (#1620): the person's agents in main, one added by another agent beside the transcript.
    public func openingRegion(forAgent agent: AgentID) -> LayoutRegion {
        guard agents.first(where: { $0.id == agent })?.addedBy != nil else { return Surface.agent(agent).defaultRegion }
        let added = agents.filter { $0.addedBy != nil && $0.id != agent }.map(\.id)
        return effectiveLayout.openingRegion(forAddedAgentBeside: Set(added))
    }
}
