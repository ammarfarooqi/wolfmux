// Checks the built site in dist/: home JSON-LD, the sitemap, unique titles and descriptions, the released version.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { before, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const SITE_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DIST = path.join(SITE_DIR, 'dist');

function htmlFiles(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) return entry.name === 'assets' ? [] : htmlFiles(full);
    return entry.name.endsWith('.html') && !fs.existsSync(path.join(SITE_DIR, 'static', entry.name)) ? [full] : [];
  });
}
const unescape = (text) => text.replaceAll('&amp;', '&').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&#39;', "'");
const pick = (html, re) => (re.exec(html) ?? [])[1];

let pages;
before(() => {
  execFileSync('node', ['build.mjs'], { cwd: SITE_DIR, stdio: 'ignore' });
  pages = htmlFiles(DIST).map((file) => {
    const html = fs.readFileSync(file, 'utf8');
    const rel = path.relative(DIST, file).split(path.sep).join('/');
    return {
      rel,
      url: rel === 'index.html' ? '/' : rel === '404.html' ? '/404.html' : `/${rel.replace(/index\.html$/, '')}`,
      html,
      title: unescape(pick(html, /<title>([^<]*)<\/title>/) ?? ''),
      description: unescape(pick(html, /<meta name="description" content="([^"]*)"/) ?? ''),
    };
  });
});

const indexed = () => pages.filter((p) => p.url !== '/404.html');

test('home page JSON-LD is a SoftwareApplication with the credibility fields', () => {
  const home = pages.find((p) => p.url === '/');
  const blocks = [...home.html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((m) => JSON.parse(m[1]));
  const nodes = blocks.flatMap((b) => b['@graph'] || [b]);
  const app = nodes.find((b) => b['@type'] === 'SoftwareApplication');
  const source = nodes.find((b) => b['@type'] === 'SoftwareSourceCode');
  assert.ok(app, 'no SoftwareApplication block');
  assert.ok(blocks.some((b) => b['@context'] === 'https://schema.org' && (b['@graph'] || []).includes(app)));
  assert.equal(app.name, 'Wolfmux');
  assert.ok(app.description.length > 50);
  assert.equal(app.operatingSystem, 'macOS');
  assert.equal(app.applicationCategory, 'DeveloperApplication');
  assert.match(app.license, /\/LICENSE$/);
  assert.deepEqual(app.author, { '@type': 'Person', name: 'Ammar Farooqi', url: 'https://github.com/ammarfarooqi' });
  assert.equal(app.codeRepository, undefined);
  assert.ok(source, 'no SoftwareSourceCode block');
  assert.equal(source.codeRepository, 'https://github.com/ammarfarooqi/wolfmux');
  assert.equal(source.programmingLanguage, 'Shell');
  assert.match(source.license, /\/LICENSE$/);
  assert.equal(app.softwareVersion, fs.readFileSync(path.join(SITE_DIR, 'RELEASED_VERSION'), 'utf8').trim());
});

test('the header shows the released version, not the source tree version', () => {
  const released = fs.readFileSync(path.join(SITE_DIR, 'RELEASED_VERSION'), 'utf8').trim();
  const home = pages.find((p) => p.url === '/');
  assert.match(home.html, new RegExp(`statusline__version">v${released.replaceAll('.', '\\.')}<`));
});

test('the sitemap lists every built page, and only those', () => {
  const xml = fs.readFileSync(path.join(DIST, 'sitemap.xml'), 'utf8');
  const locs = [...xml.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => new URL(m[1]).pathname.replace(/^\/wolfmux/, '') || '/');
  assert.deepEqual([...locs].sort(), indexed().map((p) => p.url).sort());
  assert.ok(locs.includes('/wiki/faq/'), 'the FAQ page is missing');
});

test('every page has its own title and its own description', () => {
  for (const key of ['title', 'description']) {
    const seen = new Map();
    for (const p of pages) {
      assert.ok(p[key], `${p.rel}: empty ${key}`);
      assert.ok(!seen.has(p[key]), `${key} of ${p.rel} repeats ${seen.get(p[key])}: ${p[key]}`);
      seen.set(p[key], p.rel);
    }
  }
});

test('the home pitch does not name tmux or Beads', () => {
  const home = pages.find((p) => p.url === '/');
  for (const text of [home.title, home.description]) assert.doesNotMatch(text, /tmux|beads/i);
});
