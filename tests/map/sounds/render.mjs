// WOLFMUX_PREVIEW_CHROMIUM=/path/to/chrome node --experimental-websocket tests/map/sounds/render.mjs
import { existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { execFile, execFileSync } from 'node:child_process';
import { promisify } from 'node:util';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import { openFixtureBrowser } from '../../../config/wolfmux/map/web/ui/dev/chromium-fixture.mjs';

const exec = promisify(execFile);
const previous = new URL('preview/round2/', import.meta.url);
const oldCheck = process.argv.includes('--round2');
const check = process.argv.includes('--check');
const selectedOnly = process.argv.includes('--selected');
if (oldCheck && !check) throw Error('Round 2 is read-only. Use --round2 --check.');
if (oldCheck && selectedOnly) throw Error('--selected builds the final picks only.');
const directory = oldCheck ? previous : new URL(selectedOnly ? 'preview/selected/' : 'preview/round3/', import.meta.url);
const kept = new Set(['lionB', 'dragonB', 'reviewerB', 'securityB', 'operatorB', 'writerA', 'designerB']);
const selected = new Set([...kept, 'whaleC', 'humanC', 'crewC', 'builderC', 'checkerC', 'leadC']);
const deciding = ['whale', 'human', 'crew', 'builder', 'checker', 'lead', 'reader', 'comms'];
const web = new URL('../../../config/wolfmux/map/web/', import.meta.url);
const cast = [
  ['whale', 'Whale'],
  ['lion', 'Lion'],
  ['dragon', 'Dragon'],
  ['crew', 'Crew bot'],
  ['builder', 'Builder mech'],
  ['checker', 'Scanner drone'],
  ['lead', 'Wolf captain'],
  ['reviewer', 'Scholar owl'],
  ['security', 'Armoured knight'],
  ['operator', 'Goblin mechanic'],
  ['reader', 'Archivist snail'],
  ['writer', 'Ibis scribe'],
  ['designer', 'Octopus painter'],
  ['comms', 'Courier bot'],
  ['human', 'Your wolf'],
];

// Run inside the same Chromium fixture as the other map checks.
async function setup() {
  const heroes = await import('/themes/coast/full/index.js');
  const beasts = await import('/themes/coast/full/beasts.js');
  const { wolf } = await import('/themes/coast/crew.js');
  const { bake } = await import('/themes/coast/forms.js');
  const T = await import('/vendor/three.module.min.js');
  const renderer = new T.WebGLRenderer({ antialias: true, alpha: true });
  renderer.setSize(384, 384);
  const scene = new T.Scene();
  scene.environment = heroes.environment(renderer).texture;
  const sun = new T.DirectionalLight(0xfff6ee, 2);
  sun.position.set(-3, 6, 5);
  scene.add(sun, new T.HemisphereLight(0xfffaff, 0xffdeb5, 1.35));

  window.portrait = key => {
    const beast = ['whale', 'lion', 'dragon'].includes(key);
    let model;
    if (key === 'human') {
      const object = new T.Group();
      wolf(object, { id: key }, { job: 'crew', activity: 'unknown' });
      bake(object, new T.MeshStandardMaterial({ vertexColors: true }));
      model = { object };
    } else {
      model = (beast ? beasts : heroes).build(key);
      if (beast || ['designer', 'crew', 'comms', 'writer', 'reader'].includes(key)) model.working();
      else model.quiet();
      model.update(.12);
    }
    const { object } = model;
    scene.add(object);
    object.rotation.y = ({ whale: -.92, lion: -.43, dragon: -.92, reviewer: .35, lead: -.54, builder: .29, checker: -.54 })[key] ?? -.24;
    object.rotation.x = .15;
    object.updateMatrixWorld(true); // Resolve all bones before measuring the skinned mesh.
    const box = new T.Box3().setFromObject(object, true);
    const center = box.getCenter(new T.Vector3());
    const size = box.getSize(new T.Vector3());
    const r = .53 * Math.max(size.x, size.y);
    const camera = new T.OrthographicCamera(-r, r, r, -r, .01, 200);
    camera.position.copy(center);
    camera.position.z += 80;
    renderer.render(scene, camera);
    const picture = renderer.domElement.toDataURL().split(',')[1];
    scene.remove(object);
    model.dispose?.();
    return picture;
  };

}

function waveform(samples, peak) {
  const stride = Math.ceil(samples.length / 52);
  const bars = [];
  for (let i = 0; i < samples.length; i += stride) {
    const amplitude = Math.max(...samples.slice(i, i + stride).map(Math.abs));
    const height = Math.max(1, Math.round(15 * amplitude / peak));
    bars.push(`M${2 + 4 * bars.length} ${16 - height}v${2 * height}`);
  }
  return `<svg viewBox="0 0 208 32" aria-hidden="true"><path d="${bars.join('')}"/></svg>`;
}

function wav(samples) {
  const data = Buffer.alloc(44 + samples.length * 2);
  data.write('RIFF');
  data.writeUInt32LE(data.length - 8, 4);
  data.write('WAVEfmt ', 8);
  data.writeUInt32LE(16, 16);
  data.writeUInt16LE(1, 20);
  data.writeUInt16LE(1, 22);
  data.writeUInt32LE(rate, 24);
  data.writeUInt32LE(rate * 2, 28);
  data.writeUInt16LE(2, 32);
  data.writeUInt16LE(16, 34);
  data.write('data', 36);
  data.writeUInt32LE(data.length - 44, 40);
  samples.forEach((x, i) => data.writeInt16LE(Math.round(x * 32767), 44 + i * 2));
  return data;
}

// SOURCES.md doubles as the edit list. Only fetch the exact public previews
// in that ledger, and check their bytes before passing them to the decoder.
const rate = 32000;
const clips = new URL('clips/', directory);
const originals = new URL('originals/', directory);
const manifest = await readFile(new URL('SOURCES.md', import.meta.url), 'utf8');
const [second, third] = manifest.split('## Round 3');
const rows = section => section.split('\n').filter(line => /^\| \w+ \| [ABC] \|/.test(line));
const choices = new Map();
const hashes = new Map();
// Never write to round 2. In a new worktree with no previous WAVs, use
// the same source edits for missing references inside round 3 only.
const references = new Map();
for (const name of kept) {
  const file = new URL('clips/' + name + '.wav', previous);
  if (existsSync(file)) references.set(name, file);
}
const prior = new Map();
const oldRows = rows(second);
const edits = oldCheck ? oldRows : oldRows.concat(rows(third));
for (const [index, row] of edits.entries()) {
  const [, key, letter, idea, page, author, license, date, from, to, speed, offset, gain, hz, file, digest] =
    row.split('|').map(field => field.trim());
  assert.ok(cast.some(([role]) => role === key) && author && date);
  const name = key + letter;
  const old = index < oldRows.length;
  if (!prior.has(key)) prior.set(key, new Set());
  const used = prior.get(key);
  if (!old) assert.ok(deciding.includes(key) && !used.has(digest), 'Reused recording for ' + name);
  used.add(digest);
  if (old && !oldCheck && !kept.has(name)) continue;
  if (selectedOnly && !selected.has(name)) continue;
  const cc0 = '[CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)';
  const noaa = '[Public domain, NOAA](https://commons.wikimedia.org/wiki/Template:PD-USGov-NOAA)';
  const [, id, url] = file.match(/^\[([a-zA-Z0-9_]+\.(?:mp3|ogg))\]\((https:\/\/[^)]+)\)$/);
  assert.equal(license, ['Akhumphi1x.ogg', 'Blue_whale_atlantic1.ogg'].includes(id) ? noaa : cc0);
  if (id.endsWith('.ogg')) {
    assert.ok(page.endsWith('/wiki/File:' + id + ')'));
    assert.ok(/^https:\/\/upload\.wikimedia\.org\/wikipedia\/commons\/\w\/\w\w\//.test(url) && url.endsWith('/' + id));
  } else {
    const number = id.slice(0, -4);
    assert.ok(/^https:\/\/cdn\.freesound\.org\/previews\/\d+\/\d+_\d+-hq\.mp3$/.test(url));
    assert.ok(page.endsWith('/sounds/' + number + '/)') && url.includes('/' + number + '_'));
  }
  const hash = digest.match(/^`([\da-f]{64})`$/)[1];
  if (hashes.has(id)) assert.equal(hashes.get(id).hash, hash);
  hashes.set(id, { url, hash, needed: !references.has(name) || hashes.get(id)?.needed });
  if (!choices.has(name)) choices.set(name, { idea, layers: [] });
  assert.equal(choices.get(name).idea, idea);
  const [low, high] = hz.split('-').map(Number);
  choices.get(name).layers.push({ id, from: +from, to: +to, speed: +speed, offset: +offset, gain: +gain, low, high });
}

async function prepare() {
  await mkdir(originals, { recursive: true });
  await mkdir(clips, { recursive: true });
  for (const [id, { url, hash, needed }] of hashes) {
    if (!needed) continue;
    const file = new URL(id, originals);
    let data;
    try {
      data = await readFile(file);
    } catch (error) {
      if (error.code !== 'ENOENT' || !process.argv.includes('--fetch')) throw error;
      const { stdout } = await exec('curl', ['-fsS', '--proto', '=https', '--max-time', '120',
        '--max-filesize', '18000000', url], { encoding: 'buffer', maxBuffer: 18000000 });
      assert.equal(createHash('sha256').update(stdout).digest('hex'), hash, id);
      await writeFile(file, stdout, { flag: 'wx' });
      data = stdout;
    }
    assert.equal(createHash('sha256').update(data).digest('hex'), hash, id);
  }
}

function peak(samples) {
  return samples.reduce((value, x) => Math.max(value, Math.abs(x)), 0);
}

function layer({ id, from, to, speed, offset, gain, low, high }) {
  const duration = (to - from) / speed;
  const fade = Math.min(.11, duration / 6);
  const filters = ['aresample=' + rate, 'highpass=f=' + low, 'lowpass=f=' + high,
    'asetrate=' + Math.round(speed * rate), 'aresample=' + rate, 'afade=t=in:d=0.009:curve=qua',
    'afade=t=out:st=' + (duration - fade) + ':d=' + fade];
  const data = execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-f', id.split('.')[1], '-protocol_whitelist', 'file',
    '-ss', String(from), '-t', String(to - from), '-i', fileURLToPath(new URL(id, originals)),
    '-ac', '1', '-af', filters.join(','), '-f', 'f32le', '-']);
  const samples = new Float32Array(data.buffer, data.byteOffset, data.byteLength / 4);
  const scale = gain / peak(samples);
  return { samples, start: Math.round(rate * offset), scale };
}

// Read integrated loudness and true peak from the actual 16-bit WAV.
async function measure(wav) {
  const { stderr } = await exec('ffmpeg', ['-nostdin', '-hide_banner', '-protocol_whitelist', 'file',
    '-f', 'wav', '-i', fileURLToPath(wav), '-af', 'loudnorm=print_format=json', '-f', 'null', '-']);
  const meter = JSON.parse(stderr.slice(stderr.lastIndexOf('{'), stderr.lastIndexOf('}') + 1));
  return { lufs: +meter.input_i, truePeak: +meter.input_tp };
}

async function mix(file, layers) {
  const parts = layers.map(layer);
  const mix = new Float32Array(Math.max(...parts.map(p => p.start + p.samples.length)));
  for (const { start, samples, scale } of parts) {
    for (let i = 0; i < samples.length; i++) mix[i + start] += samples[i] * scale;
  }
  const scale = .8 / peak(mix);
  let audio = mix.map(value => value * scale);
  await writeFile(file, wav(audio));
  let { lufs, truePeak } = await measure(file);
  // Compress the highest peaks only when short transients would
  // otherwise prevent matching the sustained calls.
  for (let i = 0; truePeak - lufs > 18.5 && i < 4; i++) {
    audio = audio.map(x => .8 * Math.tanh(3 * x));
    await writeFile(file, wav(audio));
    ({ lufs, truePeak } = await measure(file));
  }
  const correction = 10 ** (Math.min(-20 - lufs, -1.4 - truePeak) / 20);
  await writeFile(file, wav(audio.map(x => x * correction)));
}

if (!check) await prepare();
const levels = [];
for (const [name, choice] of choices) {
  const file = references.get(name) ?? new URL(name + '.wav', clips);
  if (!check && !references.has(name)) await mix(file, choice.layers);
  const data = await readFile(file);
  assert.equal(data.toString('ascii', 0, 4), 'RIFF');
  assert.equal(data.readUInt16LE(22), 1);
  assert.equal(data.readUInt32LE(24), rate);
  assert.equal(data.readUInt16LE(34), 16);
  assert.equal(data.readUInt32LE(40), data.length - 44);
  const samples = new Int16Array(data.buffer, data.byteOffset + 44, (data.length - 44) / 2);
  const length = samples.length / data.readUInt32LE(24);
  const { lufs, truePeak } = await measure(file);
  const edge = Math.max(peak(samples.slice(0, 16)), peak(samples.slice(-16))) / 32768;
  console.log(name, length.toFixed(3), 's', lufs, 'LUFS', truePeak, 'dBTP', 'edge', edge.toFixed(4));
  assert.ok(length > 0 && length < 2 && lufs > -35 && truePeak < 0 && peak(samples) < 32767 && edge <= .012, name);
  levels.push(lufs);
  choice.audio = data.toString('base64');
  choice.wave = waveform(samples, peak(samples));
}
for (const file of await readdir(clips)) {
  if (file.endsWith('.wav')) assert.ok(choices.has(file.slice(0, -4)), 'No source row for ' + file);
}
if (selectedOnly) {
  assert.deepEqual(new Set(choices.keys()), selected);
} else {
  for (const key of oldCheck ? cast.map(([role]) => role) : deciding) {
    for (const letter of oldCheck ? 'AB' : 'ABC') assert.ok(choices.has(key + letter), key + letter);
  }
}
for (const name of kept) assert.ok(choices.has(name), name);
const spread = Math.max(...levels) - Math.min(...levels);
console.log(choices.size, 'clips,', hashes.size, 'recordings, loudness spread', spread.toFixed(2), 'LU');
assert.ok(spread <= 3);
if (check || selectedOnly || process.argv.includes('--audio')) process.exit(0);

const server = createServer(async (req, res) => {
  if (req.url === '/') return res.end('<!DOCTYPE html><title>Map studio</title>');
  const url = new URL('.' + req.url, web);
  if (url.href.startsWith(web.href) && url.pathname.endsWith('.js')) {
    try {
      const source = await readFile(url);
      res.setHeader('Content-Type', 'text/javascript');
      return res.end(source);
    } catch { /* missing module */ }
  }
  res.writeHead(404).end();
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const scratch = await mkdtemp(new URL('studio-', directory));
let browser;
try {
  browser = await openFixtureBrowser(base, scratch);
  await browser.send('Page.enable');
  await browser.send('Page.navigate', { url: base });
  await browser.waitFor('document.title === "Map studio"');
  await browser.evaluate('(' + setup.toString() + ')()');
  const cards = [];
  const saved = [];
  const order = [...kept].map(key => key.slice(0, -1)).concat(deciding);
  for (const key of order) {
    const name = cast.find(([role]) => role === key)[1];
    const png = await browser.evaluate(`portrait("${key}")`);
    const letters = ['A', 'B', 'C'].filter(letter => choices.has(key + letter));
    const plays = letters.map(letter => {
      const { idea, audio, wave } = choices.get(key + letter);
      return `<button type="button" class="play" aria-label="Play ${name} ${letter}">
          <b>${letter}</b><span>${idea}</span>${wave}</button>
        <audio preload="auto" src="data:audio/wav;base64,${audio}"></audio>`;
    });
    if (!deciding.includes(key)) {
      saved.push(`<article><img src="data:image/png;base64,${png}" alt="">
        <h2>${name}</h2>${plays.join('')}</article>`);
      continue;
    }
    const picks = [...letters, 'None'].map(value => `<label><input type="radio" name="${key}" value="${value}"><span>${value}</span></label>`);
    cards.push(`<article data-key="${key}"><header><img src="data:image/png;base64,${png}" alt="">
      <div><small>${key}</small><h2>${name}</h2></div></header>
      ${plays.join('')}
      <fieldset><legend>Pick for ${name}</legend><strong>Pick</strong>${picks.join('')}</fieldset></article>`);
  }
  const template = await readFile(new URL('listen.html', import.meta.url), 'utf8');
  const page = new URL('index.html', directory);
  await writeFile(page, template.replace('<!-- kept -->', saved.join('\n')).replace('<!-- cards -->', cards.join('\n')));
  await browser.send('Page.navigate', { url: page.href });
  await browser.waitFor('document.querySelectorAll("audio").length === ' + choices.size);
  const played = await browser.send('Runtime.evaluate', {
    userGesture: true, awaitPromise: true, returnByValue: true,
    expression: `(async () => {
      const clips = [...document.querySelectorAll('audio')];
      for (const clip of clips) {
        clip.muted = true;
        const started = new Promise((resolve, reject) => {
          clip.onplaying = resolve;
          clip.onerror = reject;
          setTimeout(() => reject(Error('Playback timed out')), 3000);
        });
        clip.previousElementSibling.click();
        await started;
        if (clips.some(other => other !== clip && !other.paused)) return false;
      }
      const picks = [...document.querySelectorAll('fieldset')];
      picks.forEach((field, i) => field.querySelectorAll('input')[i % 4].click());
      const line = document.querySelector('#choices').value;
      let copied;
      Object.defineProperty(navigator, 'clipboard', { value: { writeText: text => copied = text } });
      await document.querySelector('#copy').onclick();
      return copied === line && line.startsWith('whale=A, human=B, crew=C, builder=None') && line.split(', ').length === picks.length
        && clips.every(clip => clip.duration > 0 && clip.duration < 2)
        && [...document.images].every(img => img.naturalWidth > 0);
    })()`,
  });
  assert.equal(played.result.value, true, 'Check local playback, pictures and pick summary');
  for (const width of [375, 1100]) {
    await browser.send('Emulation.setDeviceMetricsOverride', { width, height: 860, deviceScaleFactor: 1, mobile: width < 600 });
    assert.ok(await browser.evaluate('document.documentElement.scrollWidth <= innerWidth'));
    if (process.argv.includes('--screenshots')) {
      const { data } = await browser.send('Page.captureScreenshot', { format: 'png' });
      await writeFile(new URL('layout-' + width + '.png', directory), Buffer.from(data, 'base64'));
    }
    assert.equal(await browser.evaluate('document.querySelectorAll(".kept article").length'), kept.size);
    assert.equal(await browser.evaluate('document.querySelectorAll("fieldset input:checked").length'), deciding.length);
  }
  console.log(fileURLToPath(page));
} finally {
  server.close();
  try {
    await browser?.close();
  } catch (error) {
    // A Chrome helper can still be writing as the fixture removes its profile.
    if (error.code !== 'ENOTEMPTY') throw error;
  } finally {
    await rm(scratch, { recursive: true, force: true, maxRetries: 5 });
  }
}
