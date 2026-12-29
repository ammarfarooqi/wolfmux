import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { isMap, parseDocument } from 'yaml';
import { parseFrontMatter } from '../lib/markdown.mjs';

const repo = fileURLToPath(new URL('../../', import.meta.url));
const excluded = new Set(['node_modules', 'dist']);

function markdownFiles(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const file = path.join(directory, entry.name);
    if (entry.isDirectory() && !excluded.has(entry.name)) return markdownFiles(file);
    return entry.isFile() && entry.name.endsWith('.md') ? [file] : [];
  });
}

const files = ['site', 'docs'].flatMap((directory) => markdownFiles(path.join(repo, directory)));
const frontMatterFiles = files.map((file) => ({
  name: path.relative(repo, file),
  source: readFileSync(file, 'utf8'),
})).filter(({ source }) => /^---[ \t]*(?:\r?\n|$)/.test(source));

test('Markdown front matter is valid YAML and agrees with the site reader', async (t) => {
  assert.ok(frontMatterFiles.length > 0);
  for (const { name, source } of frontMatterFiles) {
    await t.test(name, () => {
      const match = /^---[ \t]*\r?\n([\s\S]*?)^---[ \t]*\r?$/m.exec(source);
      assert.ok(match, 'Missing closing front matter delimiter');
      const document = parseDocument(match[1]);
      assert.equal(document.errors.length, 0, document.errors.map((error) => error.message).join('\n'));
      assert.ok(isMap(document.contents), 'Front matter must be a mapping');

      const yaml = document.toJS();
      const { data } = parseFrontMatter(source);
      for (const key of ['title', 'description']) {
        assert.equal(data[key], yaml[key], `Site must display the YAML ${key} verbatim`);
      }
    });
  }
});
