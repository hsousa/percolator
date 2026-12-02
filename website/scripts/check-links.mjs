#!/usr/bin/env node
// Internal link check over a built site (scripts/website.sh build). No dependencies.
//
// Usage: node scripts/check-links.mjs <dist> [base]     (base default /percolator/)
//
// <dist> is the Worker's assets directory: a URL path /percolator/x is the file <dist>/percolator/x. Every href/src in
// every HTML file must resolve: inside the base (a link elsewhere on the domain reaches the blog, not this site), to an
// existing file, a page link with its trailing slash (trailingSlash: 'always'), a fragment to an id on its target page.
// External URLs (http(s), mailto, tel, data) are not fetched. <base>404.html must exist (not_found_handling: 404-page).
// Exit: 0 all resolve, 1 broken links (each printed), 2 usage or a missing dist.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep } from 'node:path';

const [dist, baseArg = '/percolator/'] = process.argv.slice(2);
if (!dist || !existsSync(dist) || !statSync(dist).isDirectory()) {
  console.error(`check-links: no dist directory at ${dist ?? '(none given)'}`);
  process.exit(2);
}
const base = baseArg.endsWith('/') ? baseArg : `${baseArg}/`;

function htmlFiles(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return htmlFiles(path);
    return entry.name.endsWith('.html') ? [path] : [];
  });
}

// The URL path a file is served at: <dist>/percolator/privacy/index.html -> /percolator/privacy/.
function pagePath(file) {
  const path = `/${relative(dist, file).split(sep).join('/')}`;
  return path.endsWith('/index.html') ? path.slice(0, -'index.html'.length) : path;
}

// The file a URL path is served from, or null.
function fileFor(path) {
  const file = join(dist, ...decodeURIComponent(path).split('/'));
  if (path.endsWith('/')) {
    const index = join(file, 'index.html');
    return existsSync(index) ? index : null;
  }
  return existsSync(file) && statSync(file).isFile() ? file : null;
}

const idCache = new Map();
function ids(file) {
  if (!idCache.has(file)) {
    const html = readFileSync(file, 'utf8');
    idCache.set(file, new Set([...html.matchAll(/\s(?:id|name)\s*=\s*["']([^"']+)["']/g)].map((m) => m[1])));
  }
  return idCache.get(file);
}

const attribute = /\s(href|src)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
const external = /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i;
const pages = htmlFiles(dist);
const broken = [];
let links = 0;

for (const file of pages) {
  const page = pagePath(file);
  const html = readFileSync(file, 'utf8');
  for (const match of html.matchAll(attribute)) {
    const raw = (match[2] ?? match[3] ?? '').trim();
    if (raw === '' || external.test(raw)) continue;
    links += 1;
    const resolved = new URL(raw, `https://site.invalid${page}`);
    const path = resolved.pathname;
    const fragment = decodeURIComponent(resolved.hash.slice(1));
    const report = (why) => broken.push(`${page}: ${raw} -> ${path}${resolved.hash} (${why})`);

    if (!path.startsWith(base)) {
      report(`outside ${base}`);
      continue;
    }
    const target = fileFor(path);
    if (!target) {
      const isDir = existsSync(join(dist, ...path.split('/'))) && !path.endsWith('/');
      report(isDir ? 'page link without its trailing slash' : 'no such file');
      continue;
    }
    if (fragment && target.endsWith('.html') && !ids(target).has(fragment)) report(`no id #${fragment}`);
  }
}

if (!fileFor(`${base}404.html`)) broken.push(`${base}404.html missing (not_found_handling: 404-page serves it)`);

console.log(`${pages.length} pages, ${links} internal links checked`);
if (broken.length > 0) {
  for (const line of broken) console.error(`broken: ${line}`);
  console.error(`${broken.length} broken link(s)`);
  process.exit(1);
}
