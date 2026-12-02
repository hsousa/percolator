#!/usr/bin/env node
// The compiled release notes (release-notes/<platform>/<version>.md) as the site renders them (#1181): the public text
// of each version from scripts/release-notes/read.sh (NEW and FIXED only, no issue refs), newest first. No dependencies.
// Imported by the release notes page and the home page's download caption at build time; any notes file that doesn't
// read or parse throws, so `scripts/website.sh build` fails on it.
//
// Usage: node scripts/release-notes.mjs <platform>   prints {"latest": …, "releases": […]} as JSON (tests)
//
// Paths: run from website/ (astro build and dev do; the bundle's own URL isn't the source's). read.sh is the
// checkout's; the notes it reads are under PERCOLATOR_RELEASE_ROOT when set (release.sh exports it), else the checkout.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { argv } from 'node:process';
import { pathToFileURL } from 'node:url';

const checkout = resolve(process.cwd(), '..');
const readScript = resolve(checkout, 'scripts/release-notes/read.sh');
const notesRoot = () => process.env.PERCOLATOR_RELEASE_ROOT || checkout;

const versionPattern = /^[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$/;
const sectionTitles = { NEW: 'New', FIXED: 'Fixed' };

/** Dotted versions compared component by component: 27.10 > 27.9 > 27.1.1 > 27.1. */
export function compareVersions(a, b) {
  const pa = a.split('.').map(Number);
  const pb = b.split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (d !== 0) return d;
  }
  return 0;
}

/** The compiled versions of a platform, newest first. */
export function compiledVersions(platform) {
  const dir = resolve(notesRoot(), 'release-notes', platform);
  if (!existsSync(dir)) return [];
  return readdirSync(dir)
    .filter((name) => name.endsWith('.md'))
    .map((name) => name.slice(0, -'.md'.length))
    .filter((version) => {
      if (!versionPattern.test(version)) throw new Error(`release notes: ${dir}/${version}.md isn't named <version>.md`);
      return true;
    })
    .sort((a, b) => compareVersions(b, a));
}

/** The newest compiled version of a platform, or null. */
export function latestVersion(platform) {
  return compiledVersions(platform)[0] ?? null;
}

/** read.sh's public text → [{ title, items }]; any line it doesn't expect throws. */
export function parsePublicNotes(text, where) {
  const sections = [];
  let current = null;
  for (const line of text.split('\n')) {
    if (line.trim() === '') continue;
    const heading = /^## (\S+)$/.exec(line);
    if (heading) {
      const title = sectionTitles[heading[1]];
      if (!title) throw new Error(`release notes: unexpected section '${heading[1]}' in ${where}`);
      current = { title, items: [] };
      sections.push(current);
      continue;
    }
    const item = /^- (.+)$/.exec(line);
    if (!item || !current) throw new Error(`release notes: unexpected line in ${where}: ${line}`);
    current.items.push(item[1]);
  }
  return sections.filter((section) => section.items.length > 0);
}

/** Every compiled version of a platform, newest first: [{ version, sections }]. */
export function releaseNotes(platform) {
  return compiledVersions(platform).map((version) => {
    let text;
    try {
      text = execFileSync(readScript, [platform, version], {
        encoding: 'utf8',
        env: { ...process.env, PERCOLATOR_RELEASE_ROOT: notesRoot() },
        stdio: ['ignore', 'pipe', 'pipe'],
      });
    } catch (error) {
      throw new Error(`release notes: read.sh ${platform} ${version} failed: ${error.stderr || error.message}`);
    }
    return { version, sections: parsePublicNotes(text, `${platform} ${version}`) };
  });
}

/** A note's text as HTML: escaped, `code` spans kept. */
export function inlineHTML(text) {
  const escaped = text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  return escaped.replace(/`([^`]+)`/g, '<code>$1</code>');
}

if (argv[1] && import.meta.url === pathToFileURL(argv[1]).href) {
  const platform = argv[2];
  if (!platform) {
    console.error('Usage: node scripts/release-notes.mjs <platform>');
    process.exit(2);
  }
  try {
    console.log(JSON.stringify({ latest: latestVersion(platform), releases: releaseNotes(platform) }));
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}
