# 0024. Agents open private-network pages behind site approval

- Status: Approval superseded by 0039 (host isolation rules stand)
- Issue: #958

## Context

The browser runs on the session host and is mainly used on local work, yet the host refused every agent loopback and private address, so agents fell back to the person's system browser. An agent already reaches those addresses from its shell. What the shell doesn't give is a web page using the browser to reach them. Site approval lives in the daemon; the host knows nothing of it. Public-suffix sites are too broad for private names (`ts.net` is a suffix, so one site covers a whole tailnet).

## Decision

Agents open loopback, LAN and tailnet pages once the person approves the site; discovered session dev-server ports need no approval. A private approval covers one exact host on any port; `localhost`, `127.0.0.1` and `::1` are one site. The host follows the page: under agent rules a private address is reachable only if it is the host of the navigation the daemon just requested, or of the page the tab shows. Everything else private is refused, also for approved hosts: public pages and public initiators, redirect chains that crossed a public address, and a private page reaching another private host. Link-local stays refused for everyone; the person is never gated. Private names are IP ranges, `localhost`, `*.localhost`, `*.local`, `*.lan`, `*.home.arpa`, `*.internal`, `*.ts.net` and single-label names. A saved broader or alias Deny still binds; a broader or alias Allow no longer covers a private host.

Rejected:
- Refusing all agent private addresses (before): the browser's main use is local work.
- Syncing grants to the host: approval state, revocation and restart handling in a second process.
- Daemon gate only: a private page could reach unapproved private hosts.
- Per-port approval: split frontend/API dev setups break.
- Resolving names to classify addresses: needs a proxy or CEF change.

## Consequences

- The daemon must authorize every agent navigation it sends: the host trusts the requested host.
- A link or redirect between two private hosts fails; the agent navigates explicitly.
- Residual: public DNS names resolving to private addresses, agent WebSockets (#346), service-worker traffic, an opaque-origin (sandboxed) frame navigating the top page.
- The private-host rule exists twice (host C++, `PercolatorProtocol`) and must stay in step.
