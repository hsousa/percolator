#!/usr/bin/env node
// Numbers the site states about the codebase (#1231), counted from the checkout at build time, never typed: a typed
// number rots. No dependencies; any source it can't read throws, so `scripts/website.sh build` fails on it.
//
// Usage: node scripts/repo-facts.mjs   prints the facts as JSON (tests)
//
// Paths: run from website/ (astro build and dev do), checkout = its parent, as in release-notes.mjs.
import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { argv } from 'node:process';
import { pathToFileURL } from 'node:url';

const checkout = resolve(process.cwd(), '..');
const skipDirs = new Set(['.build', '.git', 'node_modules', 'DerivedData', 'dist', 'out', '.swiftpm']);

function swiftFiles(dir) {
  const files = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (!skipDirs.has(entry.name) && !entry.name.startsWith('.')) files.push(...swiftFiles(join(dir, entry.name)));
    } else if (entry.name.endsWith('.swift')) {
      files.push(join(dir, entry.name));
    }
  }
  return files;
}

/** Swift Testing tests: `@Test` attributes across the Swift trees. */
export function testCount() {
  let count = 0;
  for (const root of ['packages', 'apps', 'tools']) {
    for (const file of swiftFiles(resolve(checkout, root))) {
      count += (readFileSync(file, 'utf8').match(/^\s*@Test\b/gm) ?? []).length;
    }
  }
  return count;
}

/** Architecture decision records: `docs/adr/NNNN-*.md`. */
export function adrs() {
  const dir = resolve(checkout, 'docs/adr');
  return readdirSync(dir)
    .filter((name) => /^\d{4}-.+\.md$/.test(name))
    .sort()
    .map((name) => {
      const text = readFileSync(join(dir, name), 'utf8');
      const title = text.match(/^#\s+(.+)$/m)?.[1].replace(/^\d+\.?\s*/, '').trim() ?? name;
      return { number: Number(name.slice(0, 4)), file: name, title };
    });
}

/** The agent tools `percolator-mcp` serves: each tool's `name: "…"` in PercolatorMCPKit. */
export function mcpTools() {
  const dir = resolve(checkout, 'packages/PercolatorCore/Sources/PercolatorMCPKit');
  const names = new Set();
  for (const file of readdirSync(dir).filter((name) => name.endsWith('.swift'))) {
    for (const match of readFileSync(join(dir, file), 'utf8').matchAll(/\bname: "([a-z][a-z0-9_]+)"/g)) {
      names.add(match[1]);
    }
  }
  if (names.size === 0) throw new Error(`no MCP tools found in ${dir}`);
  return [...names].sort();
}

/** `ProtocolVersion.current`: the wire version peers speak today. */
export function protocolVersion() {
  const file = resolve(checkout, 'packages/PercolatorProtocol/Sources/PercolatorProtocol/ProtocolVersion.swift');
  const match = readFileSync(file, 'utf8').match(/static let current = (\d+)/);
  if (!match) throw new Error(`no ProtocolVersion.current in ${file}`);
  return Number(match[1]);
}

/** A count rounded down to a friendly floor: 19,928 → "19,000+". */
export function atLeast(n) {
  const step = n >= 10000 ? 1000 : n >= 1000 ? 500 : n >= 100 ? 50 : 1;
  const floor = Math.floor(n / step) * step;
  return floor === n ? n.toLocaleString('en-US') : `${floor.toLocaleString('en-US')}+`;
}

export function repoFacts() {
  const tests = testCount();
  const records = adrs();
  const tools = mcpTools();
  return {
    tests,
    testsLabel: atLeast(tests),
    adrs: records,
    adrCount: records.length,
    mcpTools: tools,
    protocolVersion: protocolVersion(),
  };
}

if (argv[1] && import.meta.url === pathToFileURL(argv[1]).href) {
  console.log(JSON.stringify(repoFacts(), null, 2));
}
