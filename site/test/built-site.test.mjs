import { gzipSync } from 'node:zlib';
// Checks the built site in dist/: home JSON-LD, the sitemap, unique titles and descriptions, the released version.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { capabilitiesPath, capabilityGroups, featuredCapabilities } from '../capabilities.mjs';
import { escapeHtml } from '../lib/markdown.mjs';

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
const withoutCodeTags = (html) => html.replaceAll(/<code>(.*?)<\/code>/g, (_, code) => code.replaceAll(/<[^>]*>/g, ''));
const literalText = (text) => escapeHtml(text.replaceAll('`', ''));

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

test('the capabilities page is indexed and publishes every released capability with a working docs link', () => {
  const catalog = pages.find((page) => page.url === capabilitiesPath);
  assert.ok(indexed().includes(catalog));
  assert.match(catalog.html, /<h1>Capabilities<\/h1>/);
  assert.match(catalog.html, /<meta property="og:title" content="Capabilities[^"]*">/);
  assert.doesNotMatch(catalog.html, /coming with the next release/i);
  for (const { id, title, items, highlightCount } of capabilityGroups) {
    assert.ok(items.length > 0, title);
    assert.equal(highlightCount % 2, 0, title);
    assert.ok(catalog.html.includes(`<h2 id="${id}-title">${escapeHtml(title)}</h2>`));
    for (const { id, name, claim, docs } of items) {
      const row = pick(catalog.html, new RegExp(`<li id="${id}">([\\s\\S]*?)</li>`));
      assert.ok(row, name);
      assert.ok(withoutCodeTags(row).includes(`href="/wolfmux${escapeHtml(docs)}">${literalText(name)}</a>`), name);
      assert.ok(withoutCodeTags(row).includes(`<p>${literalText(claim)}</p>`), name);
      assert.ok(claim.trim().split(/\s+/).length <= 25, name);
      const [target, anchor] = docs.split('#');
      const destination = pages.find((page) => page.url === target);
      assert.ok(destination, `${name} points to missing ${target}`);
      if (anchor) assert.ok(destination.html.includes(`id="${anchor}"`), `${name} points to missing ${docs}`);
    }
  }
});

test('capability commands, flags and identifiers render as copyable code', () => {
  const { html } = pages.find((page) => page.url === capabilitiesPath);
  const code = [...html.matchAll(/<code>(.*?)<\/code>/g)].map((match) => unescape(withoutCodeTags(match[0])));
  const copy = capabilityGroups.flatMap(({ intro, note, items }) =>
    [intro ?? '', note ?? '', ...items.flatMap(({ name, claim }) => [name, claim])]);
  const expected = copy.flatMap((text) => [...text.matchAll(/`([^`]+)`/g)].map((match) => match[1]));
  for (const token of expected) assert.ok(code.includes(token), `Expected literal code for ${token}`);
  assert.ok(code.every((token) => !/[–—]/.test(token)), 'Only ASCII hyphens belong in command text');
  const flags = code.flatMap((token) => token.split(' ').filter((word) => word.startsWith('--')));
  assert.ok(flags.length > 0);
  for (const flag of flags) {
    assert.ok(html.includes(`<span class="command-word">${escapeHtml(flag)}</span>`), `Expected one unbroken word for ${flag}`);
  }
});

test('the home highlights six catalog entries and every page links to the catalog', () => {
  const home = pages.find((page) => page.url === '/').html;
  const section = pick(home, /<section id="capabilities"[^>]*>([\s\S]*?)<\/section>/);
  assert.ok(section);
  assert.match(section, /href="\/wolfmux\/capabilities\/">All capabilities/);
  assert.doesNotMatch(section, /coming with the next release/i);
  const cards = [...section.matchAll(/<h3><a href="\/wolfmux\/capabilities\/#([a-z0-9-]+)">/g)];
  assert.equal(cards.length, 6);
  assert.deepEqual(cards.map((match) => match[1]), featuredCapabilities.map(({ id }) => id));
  for (const { name, claim } of featuredCapabilities) {
    assert.ok(withoutCodeTags(section).includes(`${literalText(name)}</a>`));
    assert.ok(withoutCodeTags(section).includes(`<p>${literalText(claim)}</p>`));
  }
  for (const { url, html } of pages) {
    for (const nav of ['Main', 'Footer']) {
      const links = pick(html, new RegExp(`<nav aria-label="${nav}">([\\s\\S]*?)</nav>`));
      assert.match(links ?? '', /href="\/wolfmux\/capabilities\/">Capabilities/, `${nav} navigation on ${url}`);
    }
  }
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

test('the download page and the update file name the same Mac app version', () => {
  const { version, sha256 } = JSON.parse(fs.readFileSync(path.join(SITE_DIR, 'map-download.json'), 'utf8'));
  const download = pages.find((p) => p.url === '/download/');
  assert.ok(download);
  assert.equal(fs.readFileSync(path.join(DIST, 'download/version.txt'), 'utf8'), `${version}\n`);
  assert.ok(download.html.includes(`/releases/download/v${version}/Wolfmux-Map-${version}.dmg`));
  assert.ok(download.html.includes(sha256));
  assert.doesNotMatch(download.html, /@[A-Z0-9_]+@/);
});
