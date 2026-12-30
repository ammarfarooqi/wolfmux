import assert from 'node:assert/strict';
import { join } from 'node:path';
import { lightBudget } from '../frame-budget.mjs';

async function sceneSample(page, mode) {
  await page.waitForFunction((expected) => {
    const sample = window.modeStats.last;
    return sample?.mode === expected && sample.agents === 50;
  }, mode);
  return page.evaluate(() => window.modeStats.last);
}

function within(sample, budget) {
  assert.ok(sample.calls <= budget.calls, `${sample.calls} calls exceeds ${budget.calls}`);
  assert.ok(sample.triangles <= budget.triangles, `${sample.triangles} triangles exceeds ${budget.triangles}`);
  assert.ok(sample.textures <= lightBudget.textures, `${sample.textures} textures exceeds ${lightBudget.textures}`);
}

export async function verifyModes(page, { output, detailedCasts, fly, setStatus }) {
  const summary = page.locator('.bay-render-mode summary');
  const menu = page.getByRole('group', { name: 'Map detail' });
  async function choose(name) {
    await summary.click();
    await menu.getByRole('button', { name, exact: true }).click();
  }

  const automatic = await sceneSample(page, 'full');
  assert.equal(await summary.textContent(), 'Full');
  assert.equal(detailedCasts(), 1, 'Automatic Full must keep the detailed cast under load');
  assert.equal(automatic.shadows, false);
  assert.deepEqual(automatic.animals, ['dragonFire', 'whaleDance', 'lionRoar']);
  await choose('Full');
  await page.waitForFunction(() => window.modeStats.last.shadows === true);
  if (output) await page.screenshot({ path: join(output, 'full.png') });

  await choose('Light');
  const light = await sceneSample(page, 'light');
  assert.equal(await summary.textContent(), 'Light');
  assert.equal(light.shadows, false);
  assert.deepEqual(light.animals, []);
  assert.ok(light.dpr <= 1);
  within(light, lightBudget.idle);
  if (output) await page.screenshot({ path: join(output, 'light.png') });

  await page.evaluate(() => { window.modeStats.peak = {}; });
  fly();
  await page.waitForFunction(() => window.modeStats.last.effects === 6);
  await page.waitForFunction(() => window.modeStats.last.effects === 0);
  const flight = await page.evaluate(() => window.modeStats.peak);
  within(flight, lightBudget.active);

  setStatus({ on_battery: true, battery_reason: 'Fixture battery', busy: false });
  await page.reload();
  await sceneSample(page, 'light');
  assert.equal(detailedCasts(), 1, 'An explicit Light reload must not request detailed figures');
  await summary.click();
  assert.equal(await menu.getByRole('status').textContent(), 'Light: your choice');
  await page.keyboard.press('Escape');
  await choose('Automatic');
  const battery = await sceneSample(page, 'full');
  assert.equal(battery.shadows, false);
  assert.equal(await summary.textContent(), 'Full');

  await page.setViewportSize({ width: 390, height: 844 });
  const trigger = await summary.boundingBox();
  const controls = await page.locator('.bay-controls').boundingBox();
  assert.ok(trigger.x + trigger.width <= controls.x, 'Mode and map controls must fit at 390px');

  const counts = await page.evaluate(async () => {
    Object.defineProperties(document, {
      visibilityState: { configurable: true, get: () => 'hidden' },
      hidden: { configurable: true, get: () => true },
    });
    document.dispatchEvent(new Event('visibilitychange'));
    const before = window.modeStats.count;
    for (let i = 0; i < 12; i++) await new Promise(requestAnimationFrame);
    return [before, window.modeStats.count];
  });
  assert.equal(...counts, 'Simulated hidden must draw zero frames');
  console.log('Light renderer.info', { idle: light, flight });
  console.log('Map modes passed: Automatic Full under load and on battery, saved Light, lazy detail and simulated hidden.');
}
