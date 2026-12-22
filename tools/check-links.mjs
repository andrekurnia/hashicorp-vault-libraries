#!/usr/bin/env node
// tools/check-links.mjs — verifies that every relative Markdown link resolves.
// Dependency-free. Exits non-zero on any broken link.

import { readdirSync, readFileSync, statSync, existsSync } from 'node:fs';
import { join, relative, sep, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SKIP_DIRS = new Set(['.git', 'node_modules', '.terraform']);

function walk(dir, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (SKIP_DIRS.has(entry.name)) continue;
      walk(join(dir, entry.name), out);
    } else if (entry.isFile() && entry.name.endsWith('.md')) {
      out.push(join(dir, entry.name));
    }
  }
  return out;
}

const rel = (p) => relative(ROOT, p).split(sep).join('/');
const mdFiles = walk(ROOT).sort();

let totalLinks = 0;
let skippedExternal = 0;
const broken = [];

for (const file of mdFiles) {
  const text = readFileSync(file, 'utf8');
  // Remove fenced code blocks so example text is not treated as a link.
  const stripped = text.replace(/^```[\s\S]*?^```/gm, (m) => m.replace(/[^\n]/g, ' '));
  const linkRe = /\[[^\]]*\]\(\s*<?([^)>\s]+)>?(?:\s+"[^"]*")?\s*\)/g;
  let m;
  while ((m = linkRe.exec(stripped)) !== null) {
    let target = m[1].trim();
    if (/^(https?:|mailto:|tel:|data:)/i.test(target)) {
      skippedExternal++;
      continue;
    }
    if (target.startsWith('#')) continue; // in-page anchor
    totalLinks++;
    const withoutFragment = target.split('#')[0].split('?')[0];
    if (!withoutFragment) continue;
    let decoded = withoutFragment;
    try {
      decoded = decodeURIComponent(withoutFragment);
    } catch {
      // keep raw value if it is not valid percent-encoding
    }
    const resolved = decoded.startsWith('/')
      ? join(ROOT, decoded)
      : resolve(dirname(file), decoded);
    const ok = existsSync(resolved);
    const insideRepo = resolve(resolved).startsWith(ROOT);
    if (!ok || !insideRepo) {
      broken.push(`${rel(file)} -> ${target}`);
    }
  }
}

console.log('vault-libraries link check');
console.log(`  markdown files   : ${mdFiles.length}`);
console.log(`  relative links   : ${totalLinks}`);
console.log(`  external links   : ${skippedExternal} (not checked; docs use relative links only)`);
if (broken.length) {
  console.log(`\nBROKEN LINKS (${broken.length}):`);
  for (const b of broken) console.log(`  FAIL  ${b}`);
  process.exit(1);
}
console.log('\nOK — 0 broken links');
