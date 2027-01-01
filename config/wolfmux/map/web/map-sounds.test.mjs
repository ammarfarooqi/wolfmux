import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { createMapSounds } from './map-sounds.mjs';

function fixture({ saved, load = async () => new Response(new ArrayBuffer(1)) } = {}) {
  const document = Object.assign(new EventTarget(), { hidden: false });
  const requests = [];
  const playing = [];
  let now = 0;
  let opened = 0;
  const window = Object.assign(new EventTarget(), {
    localStorage: {
      getItem: () => saved,
      setItem: (_key, value) => { saved = value; },
    },
    performance: { now: () => now },
    fetch(url, options) {
      requests.push(url.pathname.split('/').at(-1));
      return load(url, options);
    },
    AudioContext: class {
      constructor() { opened++; }
      state = 'suspended';
      destination = {};
      async resume() { this.state = 'running'; }
      async decodeAudioData(data) { return data; }
      createBufferSource() {
        return {
          connect() {},
          disconnect() {},
          start() { playing.push(this); },
          stop() { this.stopped = true; },
          end() { this.onended?.(); },
        };
      }
    },
  });
  const sounds = createMapSounds(window, document);
  return {
    sounds, requests, playing,
    get opened() { return opened; },
    get saved() { return saved; },
    step(ms) { now += ms; },
    interact(type = 'click', isTrusted = true) {
      const event = new Event(type);
      Object.defineProperty(event, 'isTrusted', { value: isTrusted });
      document.dispatchEvent(event);
    },
    async board(hook) {
      const event = new Event('parcel-sound');
      event.detail = { type: hook, hook, key: 'project/task' };
      document.dispatchEvent(event);
      await setImmediate();
    },
    character(name, type = 'pointerup') {
      return sounds.character(name, { type, isTrusted: true });
    },
    hide(hidden) {
      document.hidden = hidden;
      document.dispatchEvent(new Event('visibilitychange'));
    },
  };
}

test('off never requests audio, and a saved on switch still needs a trusted click or key', async () => {
  const muted = fixture();
  assert.equal(muted.sounds.enabled, false);
  muted.interact();
  await muted.character('whale');
  await muted.board('lion.review');
  assert.equal(muted.opened, 0);
  assert.deepEqual(muted.requests, []);

  const enabled = fixture({ saved: 'on' });
  await enabled.board('whale.deliver');
  enabled.interact('click', false);
  await enabled.board('whale.deliver');
  assert.deepEqual(enabled.requests, []);
  enabled.interact('keydown');
  await enabled.board('whale.deliver');
  assert.deepEqual(enabled.requests, ['whale.mp3']);
  enabled.sounds.setEnabled(false);
  assert.equal(enabled.saved, 'off');
  assert.equal(enabled.playing[0].stopped, true);
  await enabled.board('lion.review');
  assert.deepEqual(enabled.requests, ['whale.mp3']);
});

test('a pending or playing cue takes the only slot and a shared cooldown lasts three seconds', async () => {
  const page = fixture({ saved: 'on' });
  const first = page.character('lion');
  await page.character('dragon');
  await first;
  await page.board('dragon.block');
  assert.deepEqual(page.requests, ['lion.mp3']);
  assert.equal(page.playing.length, 1);

  page.playing[0].end();
  page.step(2999);
  await page.board('lion.review');
  assert.equal(page.playing.length, 1);
  page.step(1);
  await page.board('lion.review');
  assert.equal(page.playing.length, 2);
  assert.deepEqual(page.requests, ['lion.mp3']);
  page.playing[1].end();
  await page.board('dragon.block');
  assert.deepEqual(page.requests, ['lion.mp3', 'dragon.mp3']);
  assert.equal(page.playing.length, 3);
});

test('unpicked characters and cues stay silent, and hiding cancels even an in-flight cue', async () => {
  const loads = [];
  const page = fixture({
    saved: 'on',
    load: (_url, { signal }) => new Promise((resolve) => loads.push({ signal, resolve })),
  });
  page.interact();
  await page.character('reader');
  await page.character('comms');
  for (const hook of ['courier.pickup', 'courier.return', 'bell.question', 'chest.coins']) {
    await page.board(hook);
  }
  assert.deepEqual(page.requests, []);

  const cue = page.character('human');
  assert.equal(loads.length, 1);
  page.hide(true);
  assert.equal(loads[0].signal.aborted, true);
  await page.board('lion.review');
  assert.deepEqual(page.requests, ['human.mp3']);
  page.hide(false);
  loads[0].resolve(new Response(new ArrayBuffer(1)));
  await cue;
  assert.equal(page.playing.length, 0);

  const next = page.character('crew');
  loads[1].resolve(new Response(new ArrayBuffer(1)));
  await next;
  page.hide(true);
  assert.equal(page.playing[0].stopped, true);
});

test('the 13 shipped files match the credits and the SHA-256 ledger within the size limit', async () => {
  const directory = new URL('./sounds/', import.meta.url);
  const files = (await readdir(directory)).sort();
  const { sounds } = fixture();
  const credits = Object.entries(sounds.credits).filter(([, authors]) => authors);
  assert.equal(files.length, 13);
  assert.deepEqual(files, credits.map(([key]) => key + '.mp3').sort());
  const sources = await readFile(new URL('../../../../tests/map/sounds/SOURCES.md', import.meta.url), 'utf8');
  const [, shipped] = sources.split('\n## Shipped clips\n');
  const rows = new Map(shipped.split('\n').filter((line) => line.startsWith('| `'))
    .map((line) => {
      const [, file, , authors, license, pages, hash] = line.split('|').map((cell) => cell.trim());
      return [file.slice(1, -1), { authors, license, pages, hash: hash.slice(1, -1) }];
    }));
  assert.deepEqual([...rows.keys()].sort(), files);
  let bytes = 0;
  for (const [key, authors] of credits) {
    const name = key + '.mp3';
    const data = await readFile(new URL(name, directory));
    bytes += data.length;
    const row = rows.get(name);
    const credited = row.authors.replace('NOAA, individual recorder unknown', 'NOAA').split('; ').join(', ');
    assert.equal(credited, authors, name);
    assert.match(row.license, /CC0 1\.0/, name);
    assert.match(row.pages, /https:\/\//, name);
    assert.equal(row.hash, createHash('sha256').update(data).digest('hex'), name);
  }
  assert.ok(bytes < 400_000, bytes + ' audio bytes');
  assert.match(rows.get('whale.mp3').license, /Public domain, NOAA/);
  assert.match(shipped, /en\.wikipedia\.org\/wiki\/File:Akhumphi1x\.ogg\) was read on 2027-01-01/);
});
