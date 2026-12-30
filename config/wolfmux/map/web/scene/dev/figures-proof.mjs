import assert from 'node:assert/strict';
import { join } from 'node:path';

const agentId = (role) => 'fixture/harbor/' + role;

async function sample(page, mode, near = false) {
  await page.waitForFunction(([quality, close]) => {
    const figure = window.figureSample;
    return figure?.mode === quality && !figure.moving && (close ? figure.span < 24 : figure.span > 35);
  }, [mode, near]);
  return page.evaluate(() => window.figureSample);
}

export async function pointOnCanvas(page, point, checkHover = true) {
  assert.ok(point && !point.outside, 'Figure target must be in the viewport');
  const offsets = [[0, 0], [0, 9], [-8, 0], [8, 0]];
  for (const [dx, dy] of offsets) {
    const x = point.x + dx;
    const y = point.y + dy;
    if (!await page.evaluate(([px, py]) => document.elementFromPoint(px, py)?.matches('.wm-map-canvas'), [x, y])) continue;
    await page.mouse.move(x, y);
    if (checkHover) {
      const pointer = await page.locator('.wm-map-canvas').evaluate((canvas) => getComputedStyle(canvas).cursor);
      if (pointer !== 'pointer') continue;
    }
    await page.mouse.click(x, y);
    return;
  }
  assert.fail('No visible pointer target near the figure');
}

export async function verifyFigures(page, output) {
  const summary = page.locator('.bay-render-mode summary');
  const brand = page.locator('.bay-brand');
  const harbor = page.locator('.bay-team').filter({ hasText: 'harbor' }).first();
  const rest = page.locator('.bay-team').filter({ hasText: 'surveys' }).first();
  const region = (name) => page.getByRole('region', { name, exact: true });
  async function mode(name) {
    await summary.click();
    await page.getByRole('group', { name: 'Map detail' }).getByRole('button', { name, exact: true }).click();
  }

  let stage = await sample(page, 'full');
  assert.deepEqual(stage.signals.map(({ title }) => title).sort(), ['Dragon', 'Lion', 'Whale']);
  for (const title of ['Dragon', 'Lion', 'Whale']) {
    stage = await sample(page, 'full');
    await pointOnCanvas(page, stage.signals.find((signal) => signal.title === title).point);
    const panel = region(title);
    await panel.getByText('What it means', { exact: true }).waitFor();
    await panel.getByText('Right now', { exact: true }).waitFor();
    assert.equal(await panel.getByRole('textbox').count(), 0);
    assert.equal(await panel.getByRole('button', { name: /^Ping/ }).count(), 0);
    if (output) await page.screenshot({ path: join(output, title.toLowerCase() + '.png') });
    await panel.getByRole('button', { name: 'Close' }).click();
  }

  await page.getByRole('button', { name: 'Find teams and agents' }).click();
  const dragon = region('Directory').getByRole('button', { name: 'Dragon', exact: true });
  await dragon.press('Enter');
  await region('Dragon').getByText('Right now', { exact: true }).waitFor();
  await region('Dragon').getByRole('button', { name: 'Close' }).click();
  stage = await sample(page, 'full');
  await pointOnCanvas(page, stage.human);
  await region('You').getByText('Map operator').waitFor();
  await page.waitForFunction(() => window.figureSample.signals.length === 0);

  for (const quality of ['full', 'light', 'full']) {
    await brand.click();
    await mode(quality === 'light' ? 'Light' : 'Full');
    stage = await sample(page, quality);
    assert.equal(stage.signals.length, quality === 'light' ? 0 : 3);
    const farAgent = stage.agents.find(({ id }) => id === 'fixture/atlas/lead');
    await pointOnCanvas(page, farAgent.point);
    await region('lead').waitFor().catch(async (error) => {
      const displayed = await page.locator('.bay-drawer h2').allTextContents();
      throw Error(`Far ${quality} lead opened ${displayed.join(', ') || 'no drawer'}`, { cause: error });
    });
    await brand.click();
    await sample(page, quality);
    await harbor.click();
    if (quality === 'full') await page.waitForFunction(() =>
      window.figureSample.heroes.some(({ role, alpha }) => role === 'security' && alpha === 1));
    stage = await sample(page, quality, true);
    await pointOnCanvas(page, stage.agents.find(({ id }) => id === agentId('security')).point);
    await region('security').waitFor();
    await page.waitForFunction(() => window.figureSample.signals.length === 0);
    await brand.click();
    await sample(page, quality);
    await rest.click();
    stage = await sample(page, quality, true);
    const asleep = stage.agents.find(({ id, state, point }) =>
      id === 'fixture/surveys/reader' && state === 'asleep' && point && !point.outside);
    assert.ok(asleep, 'The fixture must include a visible sleeping agent');
    await pointOnCanvas(page, asleep.lowPoint ?? asleep.point);
    await region(asleep.role).waitFor().catch(async (error) => {
      const displayed = await page.locator('.bay-drawer h2').allTextContents();
      throw Error(`Sleeping ${quality} reader opened ${displayed.join(', ') || 'no drawer'}`, { cause: error });
    });
  }
  console.log('Figure picks passed: all three signals, keyboard access, human, and Full/Light agents far, near and asleep.');
}
