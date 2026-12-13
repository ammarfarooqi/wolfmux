import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  createLinkResolver,
  parseFrontMatter,
  renderMarkdown,
  slugify,
  truncate,
} from '../lib/markdown.mjs';

const routes = new Map([
  ['docs/USAGE.md', '/docs/usage/'],
  ['docs/adr/README.md', '/docs/adr/'],
  ['docs/adr/0016-worktree-guard.md', '/docs/adr/0016-worktree-guard/'],
]);
const resolverFor = (sourcePath) =>
  createLinkResolver({
    sourcePath,
    routes,
    base: '/wolfmux',
    blobUrl: 'https://github.com/o/r/blob/main',
    assetDirs: { 'docs/diagrams': '/assets/diagrams' },
  });

test('slugify gives the id GitHub gives a heading', () => {
  assert.equal(slugify('Upgrading from v1.23.0'), 'upgrading-from-v1230');
  assert.equal(slugify('3. The keys'), '3-the-keys');
  assert.equal(slugify('`teamctl done` runs the checks'), 'teamctl-done-runs-the-checks');
  assert.equal(slugify('Turn it on, turn it off'), 'turn-it-on-turn-it-off');
});

test('truncate cuts at a word and leaves short text alone', () => {
  assert.equal(truncate('short text'), 'short text');
  const cut = truncate('word '.repeat(60), 40);
  assert.ok(cut.length <= 40);
  assert.ok(cut.endsWith('word…'));
});

test('parseFrontMatter reads keys and returns the body', () => {
  const { data, body } = parseFrontMatter('---\ntitle: A: b\norder: 10\n---\n\nText');
  assert.deepEqual(data, { title: 'A: b', order: '10' });
  assert.equal(body.trim(), 'Text');
});

test('parseFrontMatter returns the source when there is none', () => {
  assert.deepEqual(parseFrontMatter('# Hi'), { data: {}, body: '# Hi' });
});

test('a relative link to a rendered doc becomes a site link and keeps its anchor', () => {
  const { resolveLink } = resolverFor('docs/SETUP.md');
  assert.equal(resolveLink('USAGE.md#optional-beads-backend'), '/wolfmux/docs/usage/#optional-beads-backend');
  assert.equal(resolveLink('adr/0016-worktree-guard.md'), '/wolfmux/docs/adr/0016-worktree-guard/');
  assert.equal(resolveLink('adr/'), '/wolfmux/docs/adr/');
});

test('a link to a file with no page goes to GitHub', () => {
  const { resolveLink } = resolverFor('docs/SETUP.md');
  assert.equal(resolveLink('../tests/smoke.sh'), 'https://github.com/o/r/blob/main/tests/smoke.sh');
});

test('external, anchor and root-absolute links', () => {
  const { resolveLink } = resolverFor('site/wiki/faq.md');
  assert.equal(resolveLink('https://example.com/a'), 'https://example.com/a');
  assert.equal(resolveLink('#top'), '#top');
  assert.equal(resolveLink('/wiki/faq/'), '/wolfmux/wiki/faq/');
});

test('a diagram image is served from the site assets', () => {
  const { resolveImage } = resolverFor('docs/diagrams/README.md');
  assert.equal(resolveImage('hero.svg'), '/wolfmux/assets/diagrams/hero.svg');
});

test('renderMarkdown lifts the H1, numbers duplicate ids and lists links', () => {
  const result = renderMarkdown('# Title\n\nFirst **para**.\n\n## Same\n\n## Same\n\n[x](https://e.com)\n');
  assert.equal(result.title, 'Title');
  assert.equal(result.lead, 'First para.');
  assert.deepEqual(result.paragraphs, ['First para.', 'x']);
  assert.ok(!result.html.includes('<h1'));
  assert.deepEqual(result.headings.map((h) => h.id), ['same', 'same-1']);
  assert.deepEqual(result.links, ['https://e.com']);
  assert.ok(result.html.includes('rel="noopener"'));
});

test('a table is wrapped so it can scroll on a narrow screen', () => {
  const { html } = renderMarkdown('| a | b |\n|---|---|\n| 1 | 2 |\n');
  assert.ok(html.includes('<div class="table-scroll"'));
});
