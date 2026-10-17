/// Version of the daemon ⇄ client wire protocol. Peers must match exactly (`hello` rejects anything else with
/// `versionMismatch`, and the app restarts its bundled daemon). Bump on ANY wire addition: a request method, result
/// kind, event name, envelope type or data-frame layout. `WireSurfaceTests` pins each version's surface.
/// 5: `layout.apply`, `Session.layout`
public enum ProtocolVersion {
    public static let current = 5
}
