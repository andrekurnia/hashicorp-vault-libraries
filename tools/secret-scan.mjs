#!/usr/bin/env node
// tools/secret-scan.mjs — scans the repository for secret-shaped literals and
// accidentally committed credential files. Dependency-free; exits non-zero on findings.

import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SKIP_DIRS = new Set(['.git', 'node_modules', '.terraform', 'tools']);

function walk(dir, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (SKIP_DIRS.has(entry.name)) continue;
      walk(join(dir, entry.name), out);
    } else if (entry.isFile()) {
      out.push(join(dir, entry.name));
    }
  }
  return out;
}

const rel = (p) => relative(ROOT, p).split(sep).join('/');

const PLACEHOLDER_TOKEN = /^(?:<[^>]+>|\$[A-Za-z_{][^"'\s]*|\$\([^)]*\)|changeme|\$\{[^}]+\})$/;
const PATTERNS = [
  ['Vault service token (hvs.)', /\bhv[sb]\.[A-Za-z0-9_-]{16,}/g],
  ['Vault legacy/batch token (s./b.)', /\b[sb]\.[A-Za-z0-9]{24,}\b/g],
  ['private key block', /-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----/g],
  ['literal password assignment', /\b(?:password|passwd|bindpass)\s*[:=]\s*["'][^"'<>$\{\s]{4,}["']/gi],
  ['long base64-like blob', /(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{64,}={0,2}(?![A-Za-z0-9+/])/g],
  ['Vault token assignment with literal value', /\bVAULT_TOKEN\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s`'")\],;]+))/g],
];

function isPlaceholderMatch(name, s) {
  if (name.startsWith('long base64')) return /^[0-9a-f]+$/i.test(s) || /^[A-Za-z0-9_-]+$/.test(s);
  if (name.startsWith('literal password')) return /(<|>|\$|\{\{|changeme|example|placeholder|REPLACE|YOUR_|xxx)/i.test(s);
  return false;
}

const findings = [];
const files = walk(ROOT).sort();
let scanned = 0;
for (const abs of files) {
  const r = rel(abs);
  const base = r.split('/').pop();
  if ((base === '.env' || base.endsWith('.env')) && base !== '.env.example') {
    findings.push(`${r}: committed .env file`);
  }
  if (base.endsWith('.tfstate') || /\.tfstate\./.test(base)) {
    findings.push(`${r}: committed Terraform state file`);
  }
  if (base.endsWith('.snapshot') || base.endsWith('.snap')) {
    findings.push(`${r}: committed Vault snapshot file`);
  }
  const text = readFileSync(abs, 'utf8');
  scanned++;
  for (const [name, re] of PATTERNS) {
    re.lastIndex = 0;
    let m;
    while ((m = re.exec(text)) !== null) {
      const s = m[0];
      if (name.startsWith('Vault token assignment')) {
        const val = m[1] ?? m[2] ?? m[3] ?? '';
        if (PLACEHOLDER_TOKEN.test(val)) continue;
        findings.push(`${r}: ${name}`);
        break;
      }
      if (isPlaceholderMatch(name, s)) continue;
      const line = text.slice(0, m.index).split('\n').length;
      findings.push(`${r}:${line}: ${name}`);
      break;
    }
  }
}

console.log('vault-libraries secret scan');
console.log(`  files scanned : ${scanned}`);
if (findings.length) {
  console.log(`\nFINDINGS (${findings.length}):`);
  for (const f of findings) console.log(`  FAIL  ${f}`);
  process.exit(1);
}
console.log('\nOK — 0 secret-shaped literals');
