import assert from 'node:assert/strict';
import { join } from 'node:path';

import { heroRoles } from '../hero-layer.js';

const visibleRoles = [...heroRoles].sort();
const heroCount = visibleRoles.length;

function memory({ geometries, textures }) {
  return { geometries, textures };
}

function sample(page) {
  return page.evaluate(() => window.modeStats.last);
}

async function rendered(page, mode, count) {
  await page.waitForFunction(([expected, total]) => {
    const frame = window.modeStats.last;
    return frame?.mode === expected && !frame.moving && frame.heroes.length === total && frame.heroes.every((hero) => hero.alpha === 1);
  }, [mode, count], { timeout: 15000 });
  return sample(page);
}

function percentiles(numbers) {
  const sorted = numbers.slice().sort((a, b) => a - b);
  const at = (p) => +sorted[Math.ceil((sorted.length - 1) * p)].toFixed(2);
  return { p50: at(.5), p95: at(.95) };
}

async function timing(page, name) {
  await page.evaluate(() => { window.modeStats.timing = []; });
  const frames = await page.evaluate(() => new Promise((ready) => setTimeout(() => {
    const samples = window.modeStats.timing;
    window.modeStats.timing = null;
    ready(samples);
  }, 3500)));
  assert.ok(frames.length > 10);
  const intervals = frames.slice(1).map(([at], i) => at - frames[i][0]);
  const profile = {
    state:name, samples:frames.length, frameIntervalMs:percentiles(intervals),
    drawCallbackMs:percentiles(frames.map(([, elapsed]) => elapsed)),
  };
  console.log('50-agent timing', JSON.stringify(profile));
  return profile;
}

export async function verifyHeroes(page, { output, heroFiles, quick, omitAgent, expandRoster, restoreSnapshot }) {
  const menu = page.getByRole('group', { name: 'Map detail' });
  const summary = page.locator('.bay-render-mode summary');
  const harbor = page.locator('.bay-team').filter({ hasText: 'harbor' }).first();
  const overview = page.locator('.bay-brand');
  async function choose(mode) {
    await summary.click();
    await menu.getByRole('button', { name: mode, exact: true }).click();
  }
  async function picture(name) {
    if (output) await page.screenshot({ path: join(output, name + '.png') });
  }

  await rendered(page, 'light', 0);
  assert.equal(heroFiles.length, 0, 'Starting in Light must not fetch hero assets');
  await picture('light-far');
  await harbor.click();
  await page.waitForFunction(() => window.modeStats.last?.span < 24);
  const lightNear = await rendered(page, 'light', 0);
  assert.equal(heroFiles.length, 0, 'Even near Light must not fetch hero assets');
  await picture('light-near');
  await overview.click();
  await choose('Full');
  await page.waitForFunction(() => window.modeStats.last?.span > 35);
  const far = await rendered(page, 'full', 50);
  assert.equal(far.agents, 50);
  assert.deepEqual([...new Set(far.heroes.map(({ role }) => role))].sort(), visibleRoles);
  assert.ok(heroFiles.some((path) => path.endsWith('/full/index.js')));
  await picture('full-far');
  await timing(page, 'Full overview');

  await harbor.click();
  const near = await rendered(page, 'full', heroCount);
  assert.deepEqual(near.heroes.map(({ role }) => role).sort(), visibleRoles);
  assert.ok(near.heroes.every(({ variant }) => variant === 'team'));
  assert.ok(near.compactHeroes.length > 0, 'the neighboring islands have compact Full heroes');
  assert.equal(near.heroes.find(({ role }) => role === 'builder').pose, 'waiting');
  assert.ok(heroFiles.some((path) => path.endsWith('/full/index.js')));
  await picture('full-team');
  await timing(page, 'Full team close-up with ' + heroCount + ' heroes');

  const guard = near.heroes.find(({ role }) => role === 'security');
  await page.mouse.click(guard.pick.x, guard.pick.y);
  await page.getByRole('region', { name: 'security', exact: true }).waitFor();
  await page.waitForFunction(() => window.modeStats.last.heroes.some(({ role, variant, alpha }) =>
    role === 'security' && variant === 'agent' && alpha === 1));
  await picture('full-security');

  await overview.click();
  await rendered(page, 'full', 50);
  await harbor.click();
  const checker = (await rendered(page, 'full', heroCount)).heroes.find(({ role }) => role === 'checker');
  assert.equal(checker.pose, 'waiting');
  await page.mouse.click(checker.pick.x, checker.pick.y);
  await page.getByRole('region', { name: 'checker', exact: true }).waitFor();
  await picture('full-checker');
  console.log('Full hero roles', visibleRoles.join(', '));
  if (quick) return;

  await overview.click();
  await rendered(page, 'full', 50);
  expandRoster();
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
  await page.getByText('Full: detail prioritizes leads and active figures').waitFor();
  await page.waitForFunction(() => window.modeStats.last.agents === 51 &&
    window.modeStats.last.heroes.length < 50 && window.modeStats.last.compactHeroes.length > 0);
  await picture('full-priority');
  restoreSnapshot();
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
  await page.waitForFunction(() => window.modeStats.last.agents === 50);
  const retained = await sample(page);
  assert.ok(retained.heroes.length < 50, 'priority persists when the roster shrinks');
  assert.equal(retained.shadows, false);
  assert.equal(retained.dpr, .85);
  await choose('Light');
  await rendered(page, 'light', 0);
  await choose('Full');
  await rendered(page, 'full', 50);

  // Freeze animation and camera easing so culling sees the same geometry in both samples.
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await overview.click();
  await rendered(page, 'full', 50);
  await harbor.click();
  await rendered(page, 'full', heroCount);
  omitAgent('builder');
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
  const smaller = await rendered(page, 'full', heroCount - 1);
  assert.ok(smaller.heroes.every(({ role }) => role !== 'builder'));
  restoreSnapshot();
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
  await rendered(page, 'full', heroCount);

  await choose('Light');
  await rendered(page, 'light', 0);
  const beforeLight = memory(await sample(page));
  let beforeFull;
  let afterFull;
  for (let cycle = 0; cycle < 10; cycle++) {
    await choose('Full');
    afterFull = memory(await rendered(page, 'full', heroCount));
    beforeFull ??= afterFull;
    await choose('Light');
    await rendered(page, 'light', 0);
  }
  const afterLight = memory(await sample(page));
  console.log('renderer.info.memory after 20 mode switches', JSON.stringify({ beforeLight, afterLight, beforeFull, afterFull }));
  assert.deepEqual(afterLight, beforeLight);
  assert.deepEqual(afterFull, beforeFull);

  const requests = heroFiles.length;
  await page.reload();
  const lightReload = await rendered(page, 'light', 0);
  assert.equal(lightReload.agents, 50);
  assert.equal(heroFiles.length, requests, 'A Light reload must not fetch the hero bundle');
  assert.equal(lightReload.textures, 0);
  console.log('Hero cleanup passed: leaving agent, 20 mode switches, and Light reload.', JSON.stringify({
    lightNear: memory(lightNear), lightReload: memory(lightReload),
  }));
}
