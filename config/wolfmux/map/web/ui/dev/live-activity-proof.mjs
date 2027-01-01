import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, resolve, sep } from 'node:path';
import { openFixtureBrowser } from './chromium-fixture.mjs';

const output = await mkdtemp(join(tmpdir(), 'wolfmux-activity-'));
const web = resolve('config/wolfmux/map/web');
const islands = process.env.MAP_ACTIVITY_THEME === 'islands';
const fixture = `
  import {createPanel} from '${islands ? '/assets/ui/index.js' : '/assets/themes/coast/panel.js'}';
  const at = new Date(Date.now() - 12000).toISOString();
  const panel = createPanel(document.querySelector('#panel'), {});
  const agents = Array.from({length: 80}, (_, i) => ({
    id: 'p/' + (i < 40 ? 'map' : 'core') + '/a' + i,
    role: ['Design', 'Review', 'Testing', 'Build'][i % 4] + ' ' + i,
    state: 'running', kind: 'worker', tasks: [], wrote_at: at,
    doing: {kind: 'testing', at, text: i % 2 ? 'Checking the keyboard flow' : 'Running the Map tests'},
  }));
  const teams = [['map',0], ['core',40]].map(([name,i]) => ({
    id:'p/'+name, name, agents:agents.slice(i,i+40), state:'running', counts:{in_progress:40},
  }));
  const eventAt = (seconds) => new Date(Date.now() - seconds * 1000).toISOString();
  const burstAt = new Date(Math.floor((Date.now() - 75000) / 30000) * 30000 + 8000).toISOString();
  const message = (key, title, time) => ({
    key, kind:'message', at:time, from:agents[0].id, to:agents[1].id, subject:title, title,
  });
  panel.setSnapshot({at, projects:[{id:'p',name:'Harbor',teams}], problems:[], trouble:[], prs:[],
    recent_events:Array.from({length:40}, (_, i) => message('message-'+i, 'Review reply '+i, burstAt)),
    activity_events:[
      {key:'commit', kind:'git_commit', at:eventAt(18), agent:agents[0].id, subject:'Commit 92bdca0389ef'},
      {key:'push', kind:'git_push', at:eventAt(17), agent:agents[0].id, subject:'Push recorded by Git · 92bdca0389ef'},
    ]});
  const live = new Date().toISOString();
  const lastUpdate = Date.parse(live);
  panel.setConnection('live', at, 'live', lastUpdate);
  document.querySelector('button[aria-label="Activity"]')?.click();
  panel.addEvents([message('latest', 'The keyboard flow is ready for review', live)]);
  window.fixture = {panel, lastUpdate, at, message};
`;
const server = createServer(async (req, res) => {
  const path = new URL(req.url, 'http://localhost').pathname;
  if (path === '/') {
    res.setHeader('Content-Type', 'text/html');
    return res.end('<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">' +
      '<link rel="stylesheet" href="/assets/scene/scene.css">' +
      '<link rel="stylesheet" href="/assets/ui/panel.css">' +
      '<link rel="stylesheet" href="/assets/ui/live-activity.css">' +
      (islands ? '' : '<link rel="stylesheet" href="/assets/themes/coast/interface.css">') +
      '<div id="panel"></div><script type="module" src="/fixture.js"></script>');
  }
  if (path === '/fixture.js') {
    res.setHeader('Content-Type', 'text/javascript');
    return res.end(fixture);
  }
  const file = resolve(web, path.replace(/^\/assets\//, ''));
  try {
    assert.ok(file.startsWith(web + sep));
    const contentType = {'.css':'text/css','.js':'text/javascript','.mjs':'text/javascript'};
    res.setHeader('Content-Type', contentType[extname(file)] ?? 'application/octet-stream');
    res.end(await readFile(file));
  } catch {
    res.writeHead(404).end();
  }
}).listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const browser = await openFixtureBrowser(base, output);
const {send, evaluate, waitFor} = browser;
try {
  const width = Number(process.env.MAP_ACTIVITY_WIDTH ?? 620);
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', {width, height: 770, deviceScaleFactor: 1, mobile: false});
  await send('Page.navigate', {url: base + '/'});
  await waitFor('document.querySelector(".wm-live-arrivals")?.textContent === "1 new event"');
  await evaluate(`(() => {
    const {panel, at, lastUpdate} = window.fixture;
    Date.now = () => lastUpdate + 12000;
    panel.setConnection("lost", at, "lost", lastUpdate);
  })()`);
  await waitFor('document.querySelector(".wm-live-status")?.textContent.includes("Last update 12 s ago")');
  await waitFor('[...document.querySelectorAll(".wm-live-group summary")].some(el => el.textContent.startsWith("40 events"))');
  assert.equal(await evaluate('document.querySelector(".wm-live-group").open'), false);
  assert.equal(await evaluate('document.querySelector(".wm-live-group summary").textContent.startsWith("80 current steps")'), true);
  await evaluate('Date.now = () => window.fixture.lastUpdate + 13000; window.fixture.panel.updateAge()');
  await waitFor('document.querySelector(".wm-live-status")?.textContent.includes("Last update 13 s ago")');
  const select = (index, value) => evaluate(`(() => {
    const filter = document.querySelectorAll('.wm-live-filters select')[${index}];
    filter.value = ${JSON.stringify(value)};
    filter.dispatchEvent(new Event('change'));
  })()`);
  await select(0, 'p/map');
  assert.equal(await evaluate('document.querySelectorAll(".wm-live-filters select")[1].options.length'), 41);
  await select(1, 'p/map/a0');
  await select(2, 'git_push');
  assert.equal(await evaluate('document.querySelectorAll(".wm-live-row").length'), 1);
  await select(2, '');
  await select(1, '');
  await select(0, '');
  assert.equal(await evaluate('document.querySelector(".wm-live-items").tagName'), 'UL');
  assert.equal(await evaluate('Array.from(document.querySelector(".wm-live-items").children).every(el => el.tagName === "LI")'), true);
  assert.equal(await evaluate('document.querySelector(".wm-live-group ul").firstElementChild.tagName'), 'LI');
  const behavior = await evaluate(`(() => {
    const {panel, lastUpdate, at, message} = window.fixture;
    document.querySelector('[data-activity-key="latest"]').focus();
    panel.addEvents([{...message('mail', 'Mail for you', new Date().toISOString()), to: 'human'}]);
    const focus = document.activeElement.dataset.activityKey;
    panel.setConnection('live', at, 'lost', lastUpdate);
    return {
      focus,
      stillLive: document.querySelector('.wm-live-status').textContent === 'Live',
      stepsStale: document.querySelector('.wm-live-step-status')?.textContent.includes('Steps not updated since'),
    };
  })()`);
  assert.deepEqual(behavior, {focus: 'latest', stillLive: true, stepsStale: true});
  if (!islands) {
    assert.equal(await evaluate('Boolean(document.querySelector(".bay-event-strip .bay-event-time")?.textContent.trim())'), true);
    await evaluate(`document.querySelector('button[aria-label="0 messages for you"]').click()`);
    assert.equal(await evaluate('Boolean(document.querySelector(".bay-event-log .bay-event-time")?.textContent.trim())'), true);
    await evaluate(`document.querySelector('button[aria-label="Activity"]').click(); window.fixture.panel.setOverflow(17)`);
    assert.equal(await evaluate('document.querySelector(".wm-live-overflow")?.textContent'), '17 without couriers');
  }
  await evaluate(`(() => {
    const {panel, at, lastUpdate} = window.fixture;
    Date.now = () => Date.parse(at) + 600000;
    panel.updateAge();
    panel.setConnection('lost', at, 'lost', lastUpdate);
  })()`);
  assert.equal(await evaluate('document.querySelector(".wm-live-group summary").textContent.startsWith("80 last known steps")'), true);
  const overflow = await evaluate('document.querySelector(".wm-live-activity").getBoundingClientRect().right > innerWidth');
  assert.equal(overflow, false);
  assert.deepEqual(browser.errors, []);
  const {data} = await send('Page.captureScreenshot', {format: 'png'});
  const path = join(output, (islands ? 'islands-' : 'coast-') + 'activity-' + width + '.png');
  await writeFile(path, Buffer.from(data, 'base64'));
  console.log(path);
} finally {
  await browser.close();
  server.close();
}
