#!/usr/bin/env node
// tools/validate.mjs — dependency-free static validator for vault-libraries.
// Checks structure, policy HCL hygiene, secret-shaped literals, TODO/FIXME markers
// and Enterprise keyword placement. Exits non-zero on any failure.

import { readdirSync, readFileSync, statSync, existsSync } from 'node:fs';
import { join, relative, sep, dirname, resolve, extname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const SKIP_DIRS = new Set(['.git', 'node_modules', '.terraform']);
const TEXT_EXT = new Set([
  '.md', '.hcl', '.sh', '.json', '.yaml', '.yml', '.tf', '.tfvars', '.conf',
  '.service', '.sentinel', '.example', '.txt', '.cfg', '.ini', '.ctmpl', '.tpl', '',
]);
const ALLOWED_CAPS = new Set(['create', 'read', 'update', 'patch', 'delete', 'list', 'sudo', 'deny']);
// Conventional leading mount segments for policy paths. A path is flagged when its
// first segment does not start with one of these prefixes.
const KNOWN_PREFIXES = [
  'secret', 'kv', 'sys', 'auth', 'database', 'pki', 'transit', 'aws', 'azure', 'gcp',
  'gcpkms', 'awskms', 'azurekeyvault', 'ssh', 'totp', 'identity', 'ad', 'ldap', 'cert',
  'approle', 'token', 'kubernetes', 'jwt', 'oidc', 'userpass', 'github', 'transform',
  'kmip', 'keymgmt', 'cubbyhole', 'consul', 'nomad', 'rabbitmq', 'terraform', 'plugin',
  'custom', 'secrets',
];
// Enterprise keyword detectors. `namespace` is matched only in Vault-Enterprise forms
// (sys/namespaces, X-Vault-Namespace, `vault namespace`, `namespace =`, `namespaces {`)
// so that ordinary Kubernetes namespace wording in OSS files does not trip the rule.
const ENTERPRISE_RULES = [
  ['namespace', /(sys\/namespaces?|X-Vault-Namespace|vault namespace\b|namespace\s*=|\bnamespaces\s*\{)/i],
  ['replication', /\breplication\b/i],
  ['seal_wrap', /\bseal_wrap\b|\bseal wrap\b/i],
  ['sentinel', /\bsentinel\b/i],
  ['transform', /\btransform\b/i],
  ['kmip', /\bkmip\b/i],
  ['control_group', /\bcontrol[ _-]?group/i],
];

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
const files = walk(ROOT).map((abs) => ({ abs, rel: rel(abs) })).sort((a, b) => a.rel.localeCompare(b.rel));

const failures = [];
const warnings = [];
const fail = (file, msg) => failures.push(`${file}: ${msg}`);
const warn = (file, msg) => warnings.push(`${file}: ${msg}`);

function stripStringsAndComments(text) {
  // Replaces string literals and # comments with spaces so braces can be counted.
  let out = '';
  let i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === '"') {
      out += ' ';
      i++;
      while (i < text.length && text[i] !== '"') {
        if (text[i] === '\\') i++;
        i++;
      }
      out += ' ';
      i++;
    } else if (c === '#') {
      while (i < text.length && text[i] !== '\n') i++;
    } else {
      out += c;
      i++;
    }
  }
  return out;
}

function checkBalancedBraces(file, text) {
  const stripped = stripStringsAndComments(text);
  let depth = 0;
  let minDepth = 0;
  for (const ch of stripped) {
    if (ch === '{') depth++;
    if (ch === '}') {
      depth--;
      if (depth < minDepth) minDepth = depth;
    }
  }
  if (depth !== 0 || minDepth < 0) {
    fail(file, `unbalanced braces (final depth ${depth})`);
    return false;
  }
  return true;
}

function checkPolicyHcl(file, text) {
  if (/\t/.test(text)) fail(file, 'policy contains tab characters (HCL policies must be space-indented)');
  if (!checkBalancedBraces(file, text)) return;
  const lines = text.split('\n');
  const blockRe = /^(\s*)path\s+"([^"]+)"\s*\{/;
  let foundBlocks = 0;
  for (let i = 0; i < lines.length; i++) {
    const m = lines[i].match(blockRe);
    if (!m) continue;
    foundBlocks++;
    const pathName = m[2];
    // Collect the block by brace depth.
    let depth = 0;
    let blockLines = [];
    for (let j = i; j < lines.length; j++) {
      const code = stripStringsAndComments(lines[j]);
      for (const ch of code) {
        if (ch === '{') depth++;
        if (ch === '}') depth--;
      }
      blockLines.push(lines[j]);
      if (depth === 0) break;
    }
    const block = blockLines.join('\n');
    const capMatch = block.match(/capabilities\s*=\s*\[([\s\S]*?)\]/);
    if (!capMatch) {
      fail(file, `path "${pathName}" has no capabilities = [...] line`);
    } else {
      const caps = [...capMatch[1].matchAll(/"([^"]+)"/g)].map((x) => x[1]);
      if (caps.length === 0) fail(file, `path "${pathName}" has an empty capabilities list`);
      for (const cap of caps) {
        if (!ALLOWED_CAPS.has(cap)) fail(file, `path "${pathName}" has unknown capability "${cap}"`);
        if (cap === '*') warn(file, `path "${pathName}" grants wildcard "*" capability`);
        if (cap === 'sudo') {
          const above = lines[i - 1] || '';
          if (!/#/.test(above) || !/sudo/i.test(above)) {
            warn(file, `path "${pathName}" grants sudo without an explaining comment (mentioning sudo) directly above the block`);
          }
        }
        if (cap === 'deny') {
          const above = lines[i - 1] || '';
          if (!/#/.test(above)) warn(file, `path "${pathName}" grants deny without an explaining comment directly above the block`);
        }
      }
    }
    // Comment-above requirement.
    const above = (lines[i - 1] || '').trim();
    if (!above.startsWith('#')) {
      warn(file, `path "${pathName}" is not preceded by a comment explaining its purpose`);
    }
    // Wildcard discipline: at most one trailing `*`.
    const stars = (pathName.match(/\*/g) || []).length;
    if (stars > 1 || (stars === 1 && !pathName.endsWith('/*'))) {
      fail(file, `path "${pathName}" may only use a single trailing * wildcard`);
    }
    // Conventional mount prefix.
    const seg = pathName.replace(/^\/+/, '').split('/')[0].toLowerCase();
    if (!pathName.includes('/') || !KNOWN_PREFIXES.some((p) => seg.startsWith(p))) {
      warn(file, `path "${pathName}" does not start with a conventional mount segment`);
    }
  }
  if (foundBlocks === 0) fail(file, 'no path "..." { ... } blocks found in policy file');
}

// ---- secret-shaped literal detection (shared with tools/secret-scan.mjs) ----
const PLACEHOLDER_TOKEN = /^(?:<[^>]+>|\$[A-Za-z_{][^"'\s]*|\$\([^)]*\)|changeme|\$\{[^}]+\})$/;
const TOKEN_ASSIGN_RE = /\bVAULT_TOKEN\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s`'")\],;]+))/g;
const SECRET_PATTERNS = [
  ['Vault service token (hvs.)', /\bhv[sb]\.[A-Za-z0-9_-]{16,}/],
  ['Vault legacy/batch token (s./b.)', /\b[sb]\.[A-Za-z0-9]{24,}\b/],
  ['private key block', /-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----/],
  ['literal password assignment', /\b(?:password|passwd|bindpass)\s*[:=]\s*["'][^"'<>$\{\s]{4,}["']/i],
  ['long base64-like blob', /(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{64,}={0,2}(?![A-Za-z0-9+/])/],
];

function checkSecretsIn(file, text) {
  for (const [name, re] of SECRET_PATTERNS) {
    const m = text.match(re);
    if (!m) continue;
    const s = m[0];
    if (name.startsWith('long base64') && (/^[0-9a-f]+$/i.test(s) || /^[A-Za-z0-9_-]+$/.test(s))) continue;
    if (name.startsWith('literal password') && /(<|>|\$|\{\{|changeme|example|placeholder|REPLACE|YOUR_|xxx)/i.test(s)) continue;
    fail(file, `secret-shaped literal detected (${name})`);
  }
  const tokenAssign = new RegExp(TOKEN_ASSIGN_RE.source, 'g');
  let m;
  while ((m = tokenAssign.exec(text)) !== null) {
    const val = m[1] ?? m[2] ?? m[3] ?? '';
    if (!PLACEHOLDER_TOKEN.test(val)) {
      fail(file, 'VAULT_TOKEN= assignment with a non-placeholder value');
      break;
    }
  }
  if (/\b(?:TODO|FIXME)\b/.test(text)) fail(file, 'contains TODO or FIXME marker');
}

function checkEnterprise(file, text) {
  // Link destinations are stripped: pointing at an enterprise/ folder is not a feature usage.
  const prose = text.replace(/\]\([^)]*\)/g, ']()');
  const hit = ENTERPRISE_RULES.filter(([, re]) => re.test(prose)).map(([k]) => k);
  if (hit.length === 0) return;
  if (!/Enterprise/.test(text)) {
    fail(file, `uses Enterprise feature keyword(s) [${hit.join(', ')}] without mentioning "Enterprise"`);
  }
  if (!/(^|\/)enterprise\//.test(file)) {
    fail(file, `uses Enterprise feature keyword(s) [${hit.join(', ')}] outside an enterprise/ folder`);
  }
}

// ---- structure checks ----
// A topic folder is any directory that directly contains policies/, examples/,
// verify.sh or rotate-revoke.md.
const topicRoots = new Set();
for (const f of files) {
  const parts = f.rel.split('/');
  if (parts[0] === 'tools' || parts[0] === 'use-cases' || parts[0] === '.github') continue;
  for (let k = 1; k <= parts.length - 1; k++) {
    const dir = parts.slice(0, k).join('/');
    if (!existsSync(join(ROOT, dir))) continue;
    // check whether this dir has policies or verify.sh as direct child
    const child = parts[k];
    if (child === 'policies' || child === 'verify.sh' || child === 'rotate-revoke.md' || child === 'examples') {
      topicRoots.add(dir);
    }
  }
}
const topics = [...topicRoots].sort();
for (const t of topics) {
  const abs = join(ROOT, t);
  for (const req of ['README.md', 'verify.sh', 'rotate-revoke.md']) {
    if (!existsSync(join(abs, req))) fail(t, `missing required file ${req}`);
  }
  if (!existsSync(join(abs, 'policies'))) {
    fail(t, 'missing required folder policies/');
  } else {
    const hcls = readdirSync(join(abs, 'policies')).filter((n) => n.endsWith('.hcl'));
    if (hcls.length === 0) fail(t, 'policies/ contains no .hcl policy files');
  }
  if (!existsSync(join(abs, 'config'))) {
    fail(t, 'missing required folder config/');
  } else {
    const entries = readdirSync(join(abs, 'config'));
    if (entries.length === 0) fail(t, 'config/ is empty');
  }
  const exReadme = join(abs, 'examples', 'basic', 'README.md');
  if (!existsSync(exReadme)) {
    fail(t, 'missing required file examples/basic/README.md');
  } else {
    const ex = readFileSync(exReadme, 'utf8');
    if (!ex.includes('verify.sh')) fail(`${t}/examples/basic/README.md`, 'does not link to verify.sh');
    if (!ex.includes('rotate-revoke.md')) fail(`${t}/examples/basic/README.md`, 'does not link to rotate-revoke.md');
    if (!/```/.test(ex)) fail(`${t}/examples/basic/README.md`, 'contains no fenced command blocks');
  }
}

// ---- per-file checks ----
const counts = { policies: 0, examples: 0, useCases: 0, files: files.length };
for (const f of files) {
  const parts = f.rel.split('/');
  if (parts[0] === 'tools') continue;
  const isPolicy = /(^|\/)policies\/.*\.hcl$/.test(f.rel);
  const ext = extname(f.abs).toLowerCase();
  const isText = TEXT_EXT.has(ext) || parts[parts.length - 1].startsWith('.env') || parts[parts.length - 1] === 'Dockerfile' || parts[parts.length - 1].endsWith('.Dockerfile');
  if (isPolicy) {
    counts.policies++;
    const text = readFileSync(f.abs, 'utf8');
    checkPolicyHcl(f.rel, text);
  }
  if (ext === '.hcl' && !isPolicy) {
    // Non-policy HCL (vault.hcl snippets, agent config): still enforce tabs/braces/secret rules.
    const text = readFileSync(f.abs, 'utf8');
    if (/\t/.test(text)) fail(f.rel, 'HCL config contains tab characters');
    checkBalancedBraces(f.rel, text);
  }
  if (/\/examples\/basic\/README\.md$/.test(f.rel)) counts.examples++;
  if (/^use-cases\/(common|mid|heavy)\/.*\.md$/.test(f.rel)) counts.useCases++;
  if (!isText) continue;
  const text = readFileSync(f.abs, 'utf8');
  checkSecretsIn(f.rel, text);
  checkEnterprise(f.rel, text);
  // .env files must never exist (except .env.example templates)
  const base = parts[parts.length - 1];
  if ((base === '.env' || base.endsWith('.env')) && base !== '.env.example') {
    fail(f.rel, 'real .env file present in repository');
  }
}

// ---- root metadata ----
for (const req of ['README.md', 'LICENSE', '.gitignore', 'use-cases/README.md', '.github/workflows/validate.yml']) {
  if (!existsSync(join(ROOT, req))) fail(req, 'missing required root file');
}

// ---- report ----
const byTop = {};
for (const t of topics) {
  const top = t.split('/')[0];
  byTop[top] = (byTop[top] || 0) + 1;
}
console.log('vault-libraries static validation');
console.log(`  scanned files : ${counts.files}`);
console.log(`  topic folders : ${topics.length} (${Object.entries(byTop).map(([k, v]) => `${k}: ${v}`).join(', ')})`);
console.log(`  policies      : ${counts.policies}`);
console.log(`  examples/basic: ${counts.examples}`);
console.log(`  use cases     : ${counts.useCases}`);
if (warnings.length) {
  console.log(`\nWARNINGS (${warnings.length}):`);
  for (const w of warnings) console.log(`  WARN  ${w}`);
}
if (failures.length) {
  console.log(`\nFAILURES (${failures.length}):`);
  for (const f of failures) console.log(`  FAIL  ${f}`);
  process.exit(1);
}
console.log(`\nOK — 0 failures, ${warnings.length} warning(s)`);
