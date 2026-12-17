// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// The repository (src/site.ts `repoURL`; site.ts reads import.meta.env, which the config can't import).
const repo = 'https://github.com/hsousa/percolator';

// Served by a Worker on the route butitworks.com/percolator* (website/AGENTS.md). The Worker's assets live at their URL
// paths, so the build goes to dist/percolator/: /percolator/x resolves to dist/percolator/x, and an unknown path finds
// dist/percolator/404.html (not_found_handling: 404-page walks up from the request).
export default defineConfig({
  site: 'https://butitworks.com',
  base: '/percolator',
  trailingSlash: 'always',
  outDir: './dist/percolator',
  // Stylesheets inlined: a few KB per page, and no render-blocking request before first paint.
  build: { format: 'directory', inlineStylesheets: 'always' },
  output: 'static',
  devToolbar: { enabled: false },
  integrations: [
    // The docs (#1413) at /percolator/docs/: pages in src/content/docs/docs/, themed from tokens.css (docs.css).
    starlight({
      title: 'Percolator docs',
      description: 'How to use Percolator: sessions, worktrees, agents, the iPhone app, remote Macs and the build queue.',
      favicon: '/favicon-32.png',
      head: [
        { tag: 'link', attrs: { rel: 'icon', type: 'image/png', sizes: '192x192', href: '/percolator/favicon-192.png' } },
        { tag: 'link', attrs: { rel: 'apple-touch-icon', href: '/percolator/apple-touch-icon.png' } },
      ],
      // The site's own 404 (src/pages/404.astro) stays the only one.
      disable404Route: true,
      social: [{ icon: 'github', label: 'GitHub', href: repo }],
      editLink: { baseUrl: `${repo}/edit/main/website/` },
      customCss: ['./src/styles/tokens.css', './src/styles/docs.css'],
      components: {
        SiteTitle: './src/components/docs/SiteTitle.astro',
        // Appearance follows the system, like the rest of the site: no picker.
        ThemeSelect: './src/components/docs/ThemeSelect.astro',
      },
      sidebar: [
        {
          label: 'Start here',
          items: [
            { label: 'Overview', slug: 'docs' },
            { label: 'Getting started', slug: 'docs/getting-started' },
          ],
        },
        { label: 'Guides', items: [{ autogenerate: { directory: 'docs/guides' } }] },
        { label: 'Reference', items: [{ autogenerate: { directory: 'docs/reference' } }] },
      ],
    }),
  ],
});
