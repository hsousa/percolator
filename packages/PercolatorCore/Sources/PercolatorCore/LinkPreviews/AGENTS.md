# LinkPreviews (daemon `link.preview`, #228)

Read `docs/internals/links.md` (Daemon `link.preview`) before changing the service cache/lookup sharing, provider URL matching, `gh` invocation, or the generic fetch.

- Providers in order (GitHub, then Generic last, never nil); a provider's nil = not mine, a throw ends the lookup. `LinkPreview.url` is always the caller's raw string; `LinkPreviewURL.normalized` is the cache key.
- Errors on the wire: `invalidRequest` (bad URL), `previewUnavailable` (anything else); `invalidRequest`, cancellation and abandoned lookups are never cached. Paired remote devices may ask: the host answers with its OWN `gh` login.
- `GitHubLinkProvider`: the `gh api` path is built only from regex-validated segments (no `%`; else nil = generic); argv fixed, cwd nil, env = daemon `base` (never repo config); `gh` path only via `linkPreviews.ghBinaryPath` (absolute) or `base` PATH.
- `GenericLinkProvider` is an SSRF boundary (off when `linkPreviews.generic` is false): `AddressPolicy.allowsURL` (http/https, no userinfo, port nil/80/443, no `localhost`/`*.localhost`/`*.local`/single-label unless IP literal) + `resolvesPublic` (every resolved address public; mapped/NAT64/6to4 judged by embedded v4) on the URL AND every redirect (`RedirectGuard`, >3 refused); `PanelImageFetcher` (ADR 0071) shares `AddressPolicy` and `LookupSlots`; any new non-public range goes in `AddressPolicy` + `AddressPolicyTests`. Ephemeral session: no cookies, no URL cache; 2xx HTML only, body capped. Accepted risk: DNS rebinding between guard and connect.
- Logs: host + kind/reason only, never path or query.
- Tests never hit the network or real `gh`; service tests use gates, no sleeps.
