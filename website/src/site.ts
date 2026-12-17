// Site-wide constants. URLs come from `url()` so every internal link carries the base (`/percolator/`).

export const siteName = 'Percolator';
export const tagline = 'Let it brew.';
export const description =
  'A native Mac app for Claude Code and Codex. Every task gets its own session with a terminal, diff, browser and simulator beside it. Open source, MIT licensed. iPhone app in public beta.';
export const supportEmail = 'hugo@butitworks.com';
/** The privacy page's "Last updated" date: change it with any change to what the policy says. */
export const privacyUpdated = { iso: '2026-12-02', label: 'December 2, 2026' };
export const repoURL = 'https://github.com/hsousa/percolator';
export const licenseURL = `${repoURL}/blob/main/LICENSE`;
export const buildFromSourceURL = `${repoURL}#build-and-run`;
export const contributingURL = `${repoURL}/blob/main/CONTRIBUTING.md`;
export const issuesURL = `${repoURL}/issues`;
export const downloadURL = 'https://percolator.updates.butitworks.com/Percolator.dmg';
/** The iPhone app's public TestFlight link: the external group `Public` (docs/releasing.md iOS). */
export const testFlightURL = 'https://testflight.apple.com/join/vuqE7yh1';

// Cloudflare Web Analytics site token (public, cookieless). Empty = no beacon (docs/internals/website.md Analytics).
export const analyticsToken = '';

const base = import.meta.env.BASE_URL.replace(/\/?$/, '/');

/** An internal URL under the site base: `url('privacy')` → `/percolator/privacy/`. */
export function url(path = ''): string {
  const trimmed = path.replace(/^\/+/, '');
  if (trimmed === '' || trimmed.startsWith('#')) return base + trimmed;
  // Files (favicon.png, og.png) keep their name; pages get the trailing slash `trailingSlash: 'always'` needs.
  const isFile = /\.[a-z0-9]+$/i.test(trimmed);
  return base + (isFile || trimmed.endsWith('/') ? trimmed : `${trimmed}/`);
}

// In-page sections of the home (#1231: they smooth-scroll; the nav marks the one on screen), then the other pages.
export const nav = [
  { label: 'One brew', href: url('#story'), section: 'story' },
  { label: 'iPhone', href: url('#iphone'), section: 'iphone' },
  { label: 'Details', href: url('#details'), section: 'details' },
  { label: 'Architecture', href: url('#architecture'), section: 'architecture' },
  { label: 'Agents', href: url('#agents'), section: 'agents' },
  { label: 'Open source', href: url('#open-source'), section: 'open-source' },
  { label: 'Docs', href: url('docs') },
  { label: 'GitHub', href: repoURL },
];

export const footer = [
  { label: 'Privacy', href: url('privacy') },
  { label: 'Support', href: url('support') },
  { label: 'Docs', href: url('docs') },
  { label: 'Release notes', href: url('release-notes') },
  { label: 'MIT license', href: licenseURL },
  { label: 'GitHub', href: repoURL },
  { label: 'Build from source', href: buildFromSourceURL },
];
