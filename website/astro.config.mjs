// @ts-check
import { defineConfig } from 'astro/config';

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
});
