import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

test('finalizing updates the date and tag in one pass', (t) => {
  const site = fileURLToPath(new URL('../', import.meta.url));
  const fixture = fs.mkdtempSync(path.join(site, 'node_modules', 'finalize-notes-'));
  t.after(() => fs.rmSync(fixture, { recursive: true, force: true }));
  const script = path.join(fixture, 'deploy', 'finalize-release-notes.mjs');
  fs.mkdirSync(path.dirname(script));
  fs.copyFileSync(path.join(site, 'deploy/finalize-release-notes.mjs'), script);
  const notes = path.join(fixture, 'release-notes.md');
  const earlier = '## v1.29.7 · December 18, 2026';
  const draft = '## vNEXT · DATE\n\n[Release vNEXT](https://example.invalid/tag/vNEXT)\n\n' + earlier + '\n';
  fs.writeFileSync(notes, draft);
  const run = (...args) => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });

  assert.equal(run('v1.2.3', '2028-02-30').status, 1);
  assert.equal(fs.readFileSync(notes, 'utf8'), draft);
  assert.equal(run('1.2.3', '2028-02-29').status, 1);
  assert.equal(fs.readFileSync(notes, 'utf8'), draft);
  assert.equal(run('v1.29.7', '2028-02-29').status, 1);
  assert.equal(fs.readFileSync(notes, 'utf8'), draft);

  const result = run('v1.2.3', '2028-02-29');
  assert.equal(result.status, 0, result.stderr);
  const final = '## v1.2.3 · February 29, 2028\n\n[Release v1.2.3](https://example.invalid/tag/v1.2.3)\n\n' + earlier + '\n';
  assert.equal(fs.readFileSync(notes, 'utf8'), final);
  assert.equal(run('v1.2.4', '2028-03-01').status, 1);
  assert.equal(fs.readFileSync(notes, 'utf8'), final);
});
