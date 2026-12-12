# 0046. Kept service groups hold off-by-default subgroups

- Status: Accepted
- Issue: #1364

## Context

- ADR 0045 keeps two service groups running on every private simulator: StoreKit and App Store, and Safari and web. A slimmed idle device still ran ~108 processes, and part of that came from those two groups: `amsengagementd`, `appstorecomponentsd`, web push, link tracking protection, ad attribution, password breach checks and bookmark sync. The daemons that serve in-app purchases, StoreKit testing, browsing and Web Inspector are separate (`storekitd`, `itunesstored`, `webinspectord`, `webbookmarksd`).
- A subgroup could only follow its group's default, so these daemons could not go off unless the whole group did.
- On iPhone and iPad slimmed devices with these daemons off, Safari, the share sheet, the keyboard, network, app install and launch, and UI test runs all still worked (`docs/internals/simulators.md` Footprint and slimming).

## Decision

A subgroup may declare its own default. If it doesn't, it follows its group. Precedence for a subgroup's on/off state: an override on the subgroup itself, then an override on its group, then the subgroup's own default, then its group's default. So explicitly keeping a group still keeps all of its subgroups.

StoreKit keeps `storekitd`, `appstored` (unchecked whether purchases or `AppTransaction` need it), `itunesstored`, the AMS account and storage daemons, `applicensedeliveryd` and the StoreKit UI scene. Its new subgroup `storekit.appstore` is off by default: `appstorecomponentsd`, `amsengagementd`.

Safari keeps History, Safe Browsing, `webbookmarksd`, `webinspectord` and `browserkitd`. Its new subgroup `safari.services` is off by default: `webpushd`, `webprivacyd`, `adattributiond`, `passwordbreachd`, `safarifetcherd`, `SafariBookmarksSyncAgent`.

This amends ADR 0045's list of what stays on. Everything else in 0045 stands.

Rejected:
- New top-level groups for these daemons: Settings would separate them from the service they belong to.
- Turning both groups off by default: StoreKit testing and Web Inspector need the kept part.

## Consequences

- A project that tests web push or StoreKit in-app messages (`Message`) keeps `safari.services` or `storekit.appstore`.
- The default note names 15 ids: 13 groups, then the two subgroups.
- Only a kept group's subgroups set their own default (off); a subgroup of an off group follows it.
