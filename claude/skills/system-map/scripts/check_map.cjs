// Usage: PW=<path to a playwright package> MAP=<map folder> OUT=<folder for screenshots> [FLOW=<flow id>] node check_map.cjs
// Prints one JSON line: buttons, flows, groupsOpened, flowsPlayed, errs. errs must be [] and flowsPlayed must equal flows.
const { chromium } = require(process.env.PW);
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 1680, height: 1000 } });
  const errs = [];
  p.on('pageerror', (e) => errs.push(String(e)));
  p.on('console', (m) => { if (m.type() === 'error') errs.push(m.text()); });
  await p.goto('file://' + process.env.MAP + '/index.html');
  await p.waitForTimeout(800);
  await p.screenshot({ path: process.env.OUT + '/map-rest.png' });
  const info = await p.evaluate(() => {
    const r = document.querySelector('#world').getBoundingClientRect();
    return {
      buttons: document.querySelectorAll('#world button').length,
      flows: document.querySelectorAll('#flow option').length - 1,
      world: [Math.round(r.width), Math.round(r.height)],
    };
  });
  const groups = await p.$$('#world button[aria-expanded="false"]');
  let opened = 0;
  for (const g of groups) {
    try { await g.click({ timeout: 800 }); opened += 1; } catch (e) { /* off screen */ }
  }
  await p.click('#fit');
  await p.waitForTimeout(500);
  await p.screenshot({ path: process.env.OUT + '/map-open.png' });
  const opts = await p.$$eval('#flow option', (o) => o.map((x) => x.value).filter(Boolean));
  let played = 0;
  for (const v of opts) {
    await p.selectOption('#flow', v);
    await p.waitForTimeout(150);
    const c = await p.textContent('#count');
    if (c && c.trim()) played += 1;
    for (let i = 0; i < 14; i += 1) {
      if (await p.isDisabled('#next')) break;
      await p.click('#next');
    }
  }
  if (opts.length) await p.selectOption('#flow', process.env.FLOW || opts[0]);
  await p.waitForTimeout(600);
  await p.screenshot({ path: process.env.OUT + '/map-flow.png' });
  console.log(JSON.stringify({ ...info, groupsOpened: opened, flowsPlayed: played, errs: errs.slice(0, 5) }));
  await b.close();
})();
