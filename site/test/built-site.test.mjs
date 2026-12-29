import { gzipSync } from 'node:zlib';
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

const indexed = () => pages.filter((p) => !p.html.includes('<meta name="robots" content="noindex">'));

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

test('draft release notes are excluded from navigation and the sitemap', () => {
  const notes = pages.find((p) => p.url === '/release-notes/');
  assert.ok(notes);
  const draft = fs.readFileSync(path.join(SITE_DIR, 'release-notes.md'), 'utf8').includes('draft: true');
  const home = pages.find((p) => p.url === '/');
  if (!draft) {
    assert.ok(indexed().includes(notes));
    assert.match(home.html, /href="\/wolfmux\/release-notes\/"/);
    return;
  }
  assert.match(notes.html, />Draft</);
  assert.ok(!indexed().includes(notes));
  for (const page of pages) assert.doesNotMatch(page.html, /<a\b[^>]*href="[^"]*\/release-notes\//);
  assert.match(home.html, /href="https:\/\/github.com\/ammarfarooqi\/wolfmux\/releases">Release notes/);
});

test('each page stays within the compressed stylesheet and script budgets', () => {
  const max = { css: 0, js: 0 };
  for (const { html, url } of pages) {
    const totals = { css: 0, js: 0 };
    for (const [, asset, ext] of html.matchAll(/(?:href|src)="\/wolfmux\/(assets\/[^"?]+\.(css|js))(?:\?[^"]*)?"/g)) {
      totals[ext] += gzipSync(fs.readFileSync(path.join(DIST, asset))).length;
    }
    for (const ext of ['css', 'js']) {
      assert.ok(totals[ext] > 0 && totals[ext] <= (ext === 'css' ? 30000 : 80000), url + ' ' + ext);
      max[ext] = Math.max(max[ext], totals[ext]);
    }
    for (const [tag] of html.matchAll(/<img\b[^>]*>/g)) {
      assert.match(tag, /width="\d+"/, url);
      assert.match(tag, /height="\d+"/, url);
    }
  }
  console.log('Maximum gzip bytes per page', max);
});
