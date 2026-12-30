import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const upstreamRowFactory = '_rowFactory=d.createInstance(n.DomRendererRowFactory,document)';
export const patchedRowFactory = '_rowFactory=d.createInstance(n.DomRendererRowFactory,this._document)';
export const upstreamHash = '1f991ac3b4b283ebf96e60ae23a00a52765dd3a2e46fa6fdda9f1aab032f7495';

export function patchXterm(bytes) {
  const source = bytes.toString('latin1');
  const count = source.split(upstreamRowFactory).length - 1;
  if (count !== 1) throw new Error('Expected one xterm row factory, found ' + count);
  if (createHash('sha256').update(bytes).digest('hex') !== upstreamHash) {
    throw new Error('The xterm bundle does not match the pinned upstream SHA-256');
  }
  return Buffer.from(source.replace(upstreamRowFactory, patchedRowFactory), 'latin1');
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.stdout.write(patchXterm(readFileSync(0)));
}
