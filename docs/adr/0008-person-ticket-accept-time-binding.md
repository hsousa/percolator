# 0008. Person tickets bind to the accept-time peer; exec before accept is a residual

- Status: Accepted
- Issue: #515

## Context

ADR 0007 binds a person ticket to its socket connection: the daemon sends each local connection a nonce, the app returns it over XPC, and a ticket is issued only if the XPC message's audit-token pid and pidversion equal the connection's accept-time peer. No public API gives an XPC message's audit token; `xpc_dictionary_get_audit_token` is SPI. The accept-time peer comes from `LOCAL_PEERTOKEN`, which names whichever process holds the connecting pid when the daemon accepts. A process that connects, keeps the fd in a child and execs the signed app before the accept shows the app's pidversion; a same-uid `SIGSTOP` of the daemon makes that window as long as it likes. Combined with swapping `~/.percolator`'s socket for its own listener, the relay works again. Swapping the socket needs write access to `~/.percolator`, which already lets a process add its own key to `devices.json` and pair itself (ADR 0007 residual).

## Decision

Ship the binding as ADR 0007 describes, with the SPI looked up at run time (missing: no rendezvous starts, logged once), and accept exec-before-accept as a residual alongside ADR 0007's: it needs the same write access to `~/.percolator` that already gives person authority through `devices.json`, so it opens no path for a weaker attacker. It still stops the plain relay (the nonce relayed to the real app: wrong sender).

Rejected: passing the connected socket fd over XPC and matching kernel socket identities now (immune to exec and needs no SPI, but needs a POSIX client transport for the app; deferred to #548 as hardening); refusing to ship without it (leaves the plain relay open meanwhile).

## Consequences

- Same-uid code with write access to `~/.percolator` can still become the person; this was already true via `devices.json`.
- If macOS drops `xpc_dictionary_get_audit_token`, the app is never the person until #548 lands.
- #548 replaces the nonce, the SPI and the pidversion check; it gets an ADR that supersedes this one.
