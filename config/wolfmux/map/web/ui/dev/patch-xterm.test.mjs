import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { patchedRowFactory, patchXterm, upstreamHash, upstreamRowFactory } from './patch-xterm.mjs';

test('vendored xterm matches the one-reference patch against the pinned upstream hash', () => {
  const bundle = readFileSync(new URL('../../vendor/xterm/xterm.js', import.meta.url));
  const checksum = readFileSync(new URL('../../vendor/xterm/SHA256SUMS', import.meta.url), 'utf8');
  assert.equal(createHash('sha256').update(bundle).digest('hex'), checksum.match(/^([a-f0-9]{64})  xterm\.js$/m)?.[1]);

  // Reverse the reference in memory and authenticate the recovered upstream bytes.
  // The fixture can run offline without shipping an extra copy of the bundle.
  const patched = bundle.toString('latin1');
  assert.equal(patched.split(patchedRowFactory).length - 1, 1);
  const upstream = Buffer.from(patched.replace(patchedRowFactory, upstreamRowFactory), 'latin1');
  assert.equal(createHash('sha256').update(upstream).digest('hex'), upstreamHash);
  assert.deepEqual(patchXterm(upstream), bundle);
});

test('the xterm patch rejects missing, repeated and unverified matches', () => {
  assert.throws(() => patchXterm(Buffer.from('')), /found 0/);
  assert.throws(() => patchXterm(Buffer.from(upstreamRowFactory.repeat(2))), /found 2/);
  assert.throws(() => patchXterm(Buffer.from(upstreamRowFactory)), /pinned upstream SHA-256/);
});
