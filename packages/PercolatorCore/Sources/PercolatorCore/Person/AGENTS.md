# Person verification (ADR 0005, #489)

- Peer check = LWCR `XPCListener(service:requirement:)`, not a requirement string: same send-time audit token, plus hardened runtime (`code-signing-flags`). Never `LOCAL_PEERTOKEN`.
- `PersonRequirement` from the daemon's OWN signature: team -> its team + cert category + app/menu bar bundle ids (+ hardened iff daemon hardened); no team -> both executables' cdhash pinned at launch (weaker).
- Hello: `personTicket` stripped before the handler; spent only by a welcomed local non-tool connection, before the welcome. Mark dropped at connection end.
- Messages `PersonTicketRequest`/`Reply` (Protocol) are not socket wire: no version bump.
- Kernel check is manual: signed Debug app, `log stream --predicate 'subsystem == "dev.percolator.daemon" && category == "person"'` shows "issued a person ticket" + "connection … is the person".
