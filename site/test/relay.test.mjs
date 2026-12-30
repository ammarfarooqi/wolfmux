import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { SITE } from '../config.mjs';
import { features } from '../features.mjs';
import { homeCopy } from '../home-copy.mjs';
import { renderHome } from '../pages/home.mjs';
import { screenshots, screenshotSizes, screenshotVariants, visibleSlots } from '../lib/screenshots.mjs';

const siteDir = fileURLToPath(new URL('../', import.meta.url));
const all = Object.fromEntries(Object.keys(features).map((key) => [key, true]));
const empty = path.join(siteDir, 'node_modules', 'no-shots');
function render(overrides = {}, directory = empty) {
  const flags = { ...all, ...overrides };
  const { pictures } = screenshots(flags, { directory });
  return renderHome({ site: SITE, flags, pictures, releaseUrl: SITE.repoUrl + '/releases' });
}

test('all features, then Settings off, then questions off as well', () => {
  const enabled = render();
  assert.match(enabled, /data-feature="settings"/);
  assert.match(enabled, /data-slot="settings"/);
  assert.match(enabled, /data-step="map-decision"/);
  assert.ok(enabled.includes(homeCopy.mapTyping));
  const mac = render({ settings: false });
  assert.ok(mac.includes(`<h2>${homeCopy.mac[0]}</h2>`));
  assert.match(mac, /data-slot="mac-app"/);
  assert.match(mac, /data-step="map-decision"/);
  assert.doesNotMatch(mac, /data-feature="settings"/);
  const noQuestions = render({ settings: false, answerQuestions: false });
  assert.doesNotMatch(noQuestions, /data-feature="settings"|data-step="map-decision"/);
  assert.match(noQuestions, /data-step="map-live-screen"/);
  assert.ok(noQuestions.includes(homeCopy.teamworkCoordination[1]));
});

test('each feature can be omitted without orphan images, headings or in-page links', () => {
  const keys = Object.keys(all);
  for (let mask = 0; mask < 2 ** keys.length; mask++) {
    const flags = Object.fromEntries(keys.map((name, i) => [name, Boolean(mask & (1 << i))]));
    const html = render(flags);
    const capabilities = html.indexOf('id="capabilities"');
    assert.ok(capabilities >= 0 && capabilities < html.indexOf('id="teamwork"'));
    if (flags.map) assert.ok(html.indexOf('id="product"') < capabilities);
    if (flags.macApp) assert.ok(capabilities < html.indexOf('id="mac"'));
    const live = flags.map && flags.liveScreen;
    assert.equal(html.includes('id="product"'), flags.map);
    assert.equal(html.includes('id="mac"'), flags.macApp);
    assert.equal(html.includes('data-step="map-live-screen"'), live);
    assert.equal(html.includes(homeCopy.mapTyping), live && flags.typeToAgent);
    assert.equal(html.includes('data-step="map-decision"'), flags.map && flags.answerQuestions);
    assert.equal(html.includes('data-feature="settings"'), flags.macApp && flags.settings);
    assert.doesNotMatch(html, /coming with the next release/i);
    assert.equal(html.includes('/download/">Download Wolfmux Map for Mac</a>'), flags.macApp);
    const slots = [...html.matchAll(/data-slot="([^"]+)"/g)].map((m) => m[1]);
    assert.deepEqual(slots, visibleSlots(flags));
    assert.equal((html.match(/Screenshot to come/g) ?? []).length, slots.length);
    assert.doesNotMatch(html, /<img|undefined|<ol[^>]*>\s*<\/ol>/);
    for (const [, id] of html.matchAll(/href="#([^"]+)"/g)) assert.ok(html.includes(`id="${id}"`));
  }
});

function pngHeader({ width, height }) {
  // The check reads only the signature and IHDR chunk.
  const header = Buffer.alloc(33);
  Buffer.from('89504e470d0a1a0a0000000d49484452', 'hex').copy(header);
  header.writeUInt32BE(width, 16);
  header.writeUInt32BE(height, 20);
  header[24] = 8;
  header[25] = 2;
  return header;
}

function fixture(t) {
  const root = fs.mkdtempSync(path.join(siteDir, 'node_modules', 'relay-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const directory = path.join(root, 'screenshots');
  fs.mkdirSync(directory);
  // Exercise the real guard in isolation, independently of release files in the checkout.
  for (const file of ['deploy/check-screenshots.mjs', 'lib/screenshots.mjs']) {
    fs.cpSync(path.join(siteDir, file), path.join(root, file));
  }
  fs.writeFileSync(path.join(root, 'features.mjs'), `export const features = ${JSON.stringify(all)};`);
  const { WOLFMUX_ROUGH_DIR, ...env } = process.env;
  const check = (extra) => spawnSync(process.execPath, ['deploy/check-screenshots.mjs'], {
    cwd: root, encoding: 'utf8', env: { ...env, ...extra },
  });
  const add = (name, contents = pngHeader(screenshotSizes[name.endsWith('-phone.png') ? 'phone' : 'desktop'])) =>
    fs.writeFileSync(path.join(directory, name), contents);
  return { directory, check, add };
}

test('only visible final files satisfy the guard, with phones required for both Map shots', (t) => {
  const { directory, check, add } = fixture(t);
  assert.equal(check().status, 1);
  for (const file of ['agent.png', 'overview.png', 'settings.png']) add(file);
  const result = check();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /agent-phone.png, overview-phone.png/);
  assert.match(render({}, directory), /empty phone/);
  add('agent-phone.png');
  add('overview-phone.png');
  assert.equal(check().status, 0);
  assert.equal(check({ WOLFMUX_ROUGH_DIR: '' }).status, 1);
  assert.match(check({ WOLFMUX_ROUGH_DIR: directory }).stderr, /Unset WOLFMUX_ROUGH_DIR/);
  const flags = { ...all, settings: false };
  assert.deepEqual(screenshots(flags, { directory }).missing, ['mac-app.png']);
  add('mac-app.png');
  const shots = screenshots(flags, { directory });
  assert.deepEqual(shots.missing, []);
  assert.ok(!shots.files['settings.png']);
  const html = render(flags, directory);
  assert.doesNotMatch(html, /Screenshot to come/);
  const { desktop, phone } = screenshotSizes;
  assert.ok(html.includes(`agent.png" width="${desktop.width}" height="${desktop.height}"`));
  assert.ok(html.includes(`agent-phone.png" width="${phone.width}" height="${phone.height}"`));
  for (const name of Object.keys(shots.files)) assert.ok(html.includes(`href="${SITE.base}/assets/screenshots/${name}"`));
  assert.equal((html.match(/loading="lazy"/g) ?? []).length, 2);
  assert.equal((html.match(/<source media=/g) ?? []).length, 2);
});

test('rough captures only fill a local preview and leave final files missing', (t) => {
  const { directory, add } = fixture(t);
  add('agent-light.png');
  add('overview-light.png');
  add('agent-dark.png');
  const { files, missing } = screenshots(all, { directory: empty, rough: directory });
  assert.deepEqual(Object.keys(files), ['agent.png', 'overview.png']);
  assert.equal(missing.length, 5);
  assert.deepEqual(screenshots(all, { directory }).files, {});
});

test('the full site uses density variants and keeps original PNGs out of the build', (t) => {
  const { directory, add } = fixture(t);
  const stems = ['agent', 'agent-phone', 'overview', 'overview-phone', 'mac-app'];
  const variants = [];
  for (const stem of stems) {
    add(`${stem}.png`);
    const { avif, webp } = screenshotVariants(stem);
    for (const file of [...avif, ...webp]) {
      add(file, 'encoded fixture');
      variants.push(file);
    }
  }

  const flags = { ...all, settings: false };
  const options = { directory, requireVariants: true };
  const { files, pictures, invalid } = screenshots(flags, options);
  assert.deepEqual(invalid, []);
  assert.deepEqual(Object.keys(files).sort(), variants.sort());
  const html = renderHome({ site: SITE, flags, pictures, releaseUrl: SITE.repoUrl + '/releases' });
  const phone = screenshotVariants('agent-phone');
  const desktop = screenshotVariants('agent');
  const url = (name) => `${SITE.base}/assets/screenshots/${name}`;
  const srcset = ([one, two]) => `${url(one)} 1x, ${url(two)} 2x`;
  const dimensions = ({ width, height }) => `width="${width}" height="${height}"`;
  const phoneSource = 'media="(max-width: 36rem)"';
  assert.ok(html.includes(`${phoneSource} type="image/avif" srcset="${srcset(phone.avif)}" ${dimensions(phone)}`));
  assert.ok(html.includes(`${phoneSource} type="image/webp" srcset="${srcset(phone.webp)}" ${dimensions(phone)}`));
  assert.ok(html.includes(`<img src="${url(desktop.webp[0])}" srcset="${srcset(desktop.webp)}" ${dimensions(desktop)}`));
  assert.doesNotMatch(html, /\/assets\/screenshots\/[^" ]*\.png|mac-app-phone/);
  assert.equal((html.match(/loading="eager" fetchpriority="high"/g) ?? []).length, 1);
  assert.equal((html.match(/loading="lazy"/g) ?? []).length, 2);

  fs.rmSync(path.join(directory, 'agent@2x.avif'));
  const incomplete = screenshots(flags, options);
  assert.match(incomplete.invalid[0], /agent\.png is missing agent@2x\.avif/);
  assert.ok(!('agent.png' in incomplete.files));
});

test('invalid final captures are omitted from the page and fail the publish check', (t) => {
  const { directory, check, add } = fixture(t);
  const { desktop, phone } = screenshotSizes;
  add('agent.png');
  add('agent-phone.png', pngHeader({ ...phone, width: phone.width - 1 }));
  add('overview.png', 'not an image');
  add('overview-phone.png', pngHeader(phone).subarray(0, 24));
  add('settings.png');

  const result = check();
  assert.equal(result.status, 1);
  const errors = result.stderr.split('\n');
  assert.ok(errors.some((line) => line.includes('agent-phone.png') &&
    line.includes(`${phone.width - 1}x${phone.height}`) && line.includes(`${phone.width}x${phone.height}`)), result.stderr);
  assert.ok(errors.some((line) => line.includes('overview.png') &&
    line.includes('invalid PNG signature') && line.includes(`${desktop.width}x${desktop.height}`)), result.stderr);
  assert.ok(errors.some((line) => line.includes('overview-phone.png') &&
    line.includes('truncated PNG header') && line.includes(`${phone.width}x${phone.height}`)), result.stderr);

  const { files } = screenshots(all, { directory });
  assert.deepEqual(Object.keys(files), ['agent.png', 'settings.png']);
  const html = render({}, directory);
  assert.doesNotMatch(html, /\b(?:agent-phone|overview|overview-phone)\.png/);
});
