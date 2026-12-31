// Run from the repository root with WOLFMUX_PREVIEW_CHROMIUM set. On Node 20,
// use --experimental-websocket. MAP_SCREENSHOTS enables production-page shots.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, resolve, sep } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { openFixtureBrowser, visible } from './chromium-fixture.mjs';

const web = resolve('config/wolfmux/map/web');
const output = process.env.MAP_SCREENSHOTS ? resolve(process.env.MAP_SCREENSHOTS) :
  await mkdtemp(join(tmpdir(), 'map-github-page-'));
const displayNoteOnly = process.env.MAP_DISPLAY_NOTE_ONLY;
const accountChecksOnly = process.env.MAP_GITHUB_ACCOUNTS_ONLY;
await mkdir(output, { recursive: true });
const data = JSON.parse(await readFile('tests/map/github-snapshot.json'));
const sampled = data.on.github.checked_at;
const agentId = 'shop-1a2b3c/web/bravo';
const project = (id, name, group, suffix, roles, hub = false) => ({
  id, name, teams: [{
    id: id + '/' + suffix, name: group, state: 'running', is_hub: hub,
    counts: { open: roles.length, in_progress: roles.length },
    agents: roles.map((role) => ({
      id: id + '/' + suffix + '/' + role, role, kind: role === 'lead' ? 'lead' : 'worker',
      model: 'gpt', state: 'running', branch: 'work', wrote_at: sampled, context_percent: 42,
      tasks: [{ id: 't1', title: 'Update the harbor chart', status: 'in_progress', class: 'code' }],
    })),
  }],
});
const projects = [
  project('shop-1a2b3c', 'Shop', 'Atlas', 'web', ['alpha', 'bravo'], true),
  project('site-4d5e6f', 'Site', 'Lantern', 'default', ['charlie']),
  { id: 'notes-7a8b9c', name: 'Notes', teams: [] },
];
const snapshots = Object.fromEntries(['on', 'off', 'no_gh', 'no_login'].map((key) => {
  const state = data[key];
  return [key, {
    at: sampled, served_at: sampled, projects, problems: [], blocked: [], recent_events: [], ...state,
    trouble: [...state.trouble ?? [], { kind: 'approval', agent: agentId, text: 'Approve the shop preview', since: sampled }],
    github: { ...state.github, events_id: key === 'on' ? 'login-one' : key },
  }];
}));
snapshots.access = { ...snapshots.on, prs: [], recent_events: [], trouble: snapshots.off.trouble,
  github: { ...snapshots.on.github, repos: [data.on.github.repos.find(({ state }) => state === 'no_access')] } };
snapshots.stale = { ...snapshots.on, recent_events: [],
  prs: [data.on.prs.find(({ number }) => number === 12)],
  github: { ...snapshots.on.github, repos: [data.on.github.repos.find(({ state }) => state === 'unreachable')] } };

const targets = { islands: 'ui/index.js', archipelago: 'themes/coast/panel.js' };
const mutants = {
  islands: {
    age: '    updateGithubAges(root);',
    card: '      if (prs.length) parts.splice(1, 0, githubAgentCard(snapshot.github, prs));',
    off: '    incoming = filterGithubEventBatch(incoming, snapshot?.github?.on, githubEventsId, responseId);',
    focus: '        link.dataset.focusKey = link.dataset.githubLink;',
  },
  archipelago: {
    age: '    updateGithubAges(ui);',
    card: '    return prs.length ? trackGithubLinks(githubAgentCard(snapshot.github, prs)) : null;',
    off: '      incoming = filterGithubEventBatch(incoming, snapshot.github?.on, githubEventsId, responseId);',
    focus: "      focusKeys.set(link, 'github:' + link.dataset.githubLink);",
  },
};
let mutation = null;
let mutationServed = false;
let servedSnapshot = snapshots.on;
const fixtureScript = [
  'const theme = new URLSearchParams(location.search).get("theme");',
  'const { createPanel } = await import(theme === "archipelago" ? "/assets/themes/coast/panel.js" : "/assets/ui/index.js");',
  'const panel = createPanel(document.querySelector("#panel"), { onSelect() {}, onFocusTeam() {}, onFlyTo() {} });',
  'window.panelProof = panel;',
].join('\n');

const server = createServer(async (request, response) => {
  const url = new URL(request.url, 'http://127.0.0.1');
  response.setHeader('Cache-Control', 'no-store');
  if (url.pathname === '/fixture') {
    response.setHeader('Content-Type', 'text/html');
    const coast = url.searchParams.get('theme') === 'archipelago' ?
      '<link rel="stylesheet" href="/assets/themes/coast/interface.css">' : '';
    return response.end('<!doctype html><title>GitHub page wiring</title>' +
      '<link rel="stylesheet" href="/assets/scene/scene.css"><link rel="stylesheet" href="/assets/ui/panel.css">' + coast +
      '<div id="panel"></div><script type="module" src="/fixture.js"></script>');
  }
  if (url.pathname === '/fixture.js') {
    response.setHeader('Content-Type', 'text/javascript');
    return response.end(fixtureScript);
  }
  if (url.pathname.startsWith('/api/')) {
    response.setHeader('Content-Type', 'application/json');
    const answers = {
      '/api/snapshot': servedSnapshot,
      '/api/events': { cursor: null, events: servedSnapshot.recent_events, received_at: sampled, github: servedSnapshot.github },
      '/api/asks': { asks: [], count: 0, refused_characters: [[0, 9], [11, 31], [127, 159]] },
      '/api/commands': { waiting: null, recent: [] },
    };
    return response.end(JSON.stringify(answers[url.pathname] ?? {}));
  }
  try {
    const asset = url.pathname === '/' ? 'index.html' : url.pathname.replace(/^\/assets\//, '');
    const file = resolve(web, asset);
    if (!file.startsWith(web + sep)) throw new Error('Outside fixture root');
    const contentType = { '.css': 'text/css', '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript' };
    let body = await readFile(file);
    if (mutation && asset === targets[mutation.theme]) {
      const text = body.toString();
      const match = mutants[mutation.theme][mutation.case];
      if (!text.includes(match)) throw new Error('Mutation does not match the page source');
      const replacement = mutation.theme === 'archipelago' && mutation.case === 'card' ? '    return null;' : '';
      body = text.replace(match, replacement);
      mutationServed = true;
    }
    if (asset === 'main.js') body = body.toString().replace('let cursor = null;',
      'Object.assign(window, { panelProof: panel, displayModeProof: displayMode });\nlet cursor = null;');
    response.setHeader('Content-Type', contentType[extname(file)] ?? 'application/octet-stream');
    return response.end(body);
  } catch (error) {
    response.statusCode = 404;
    response.end(error.message);
  }
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const { send, evaluate, waitFor, external, errors, close } = await openFixtureBrowser(base, output);
let visit = 0;
const linkSelector = '.map-github-section a[href$="/102"]';

async function setSnapshot(value) {
  await evaluate('window.panelProof.setSnapshot(' + JSON.stringify(value) + ')');
}

async function navigate(theme, width, fixture = false) {
  await send('Emulation.setDeviceMetricsOverride', { width, height: 900, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: base + (fixture ? '/fixture' : '/') + '?theme=' + theme +
    '&proof=' + ++visit + (fixture ? '' : '#key=fixture') });
  await waitFor('Boolean(window.panelProof)');
}

const githubEvent = (number, key, subject) => ({
  ...data.on.recent_events[2], key, number, subject, title: subject, url: 'https://github.com/example-org/shop/pull/' + number,
});
const addEvents = (events, id) => evaluate('window.panelProof.addEvents(' + JSON.stringify(events) + ',' +
  JSON.stringify({ githubEventsId: id }) + ')');
const assertPage = async (expression, message) => assert.ok(await evaluate(expression), message);
const expectedFailures = {
  age: 'the same age node updates after a minute',
  card: 'the PR card is inserted into the selected agent drawer',
  off: 'disabled GitHub rejects incoming events',
  focus: 'focus follows the replacement PR link',
};

async function checkWiring(theme, name) {
  await navigate(theme, 1440, true);
  await setSnapshot(snapshots.on);
  await evaluate('window.panelProof.select(' + JSON.stringify(agentId) + ')');
  if (name === 'card') {
    await assertPage(visible('.map-github-statuses') + '.some(e=>e.querySelectorAll("dt").length===3)', expectedFailures.card);
  } else if (name === 'age') {
    await assertPage(visible(linkSelector) + '.length===1', expectedFailures.card);
    await evaluate('window.proofAge = document.querySelector(".map-github-section [data-github-age]");' +
      'window.proofNow += 125000; window.panelProof.updateAge()');
    await assertPage('window.proofAge.isConnected && window.proofAge.textContent==="Checked 2 min ago"', expectedFailures.age);
  } else if (name === 'focus') {
    const changed = { ...snapshots.on, prs: snapshots.on.prs.map((pr) => pr.number === 102 ? { ...pr, title: 'A new title' } : pr) };
    await evaluate('window.proofLink = document.querySelector(' + JSON.stringify(linkSelector) + '); window.proofLink.focus()');
    await setSnapshot(changed);
    await assertPage('!window.proofLink.isConnected && document.activeElement===document.querySelector(' +
      JSON.stringify(linkSelector) + ')', expectedFailures.focus);
  } else {
    await evaluate('window.panelProof.select(null)');
    await setSnapshot(snapshots.off);
    await addEvents([githubEvent(503, 'off', 'Should never enter Activity')], 'login-one');
    await assertPage('!document.body.textContent.includes("Should never enter Activity")', expectedFailures.off);
  }
}

async function checkLoginChange(theme) {
  await navigate(theme, 1440, true);
  const old = githubEvent(511, 'old', 'Old login facts');
  const fresh = githubEvent(512, 'new', 'New login facts');
  const late = githubEvent(513, 'late', 'Late reply from old login');
  const standard = { key: 'regular', at: sampled, kind: 'message', from: 'human', subject: 'Keep ordinary activity' };
  const newLogin = { ...snapshots.on, github: { ...snapshots.on.github, events_id: 'login-two' }, recent_events: [fresh] };
  await setSnapshot({ ...snapshots.on, recent_events: [] });
  await addEvents([old, standard], 'login-one');
  const activity = theme === 'islands' ? '.wm-event-button' : '.bay-github-event';
  await assertPage(visible(activity) + '.some(e=>e.textContent.includes("Old login facts"))', 'the initial login has Activity');
  if (theme === 'archipelago') {
    await assertPage(visible('.bay-github-event.bay-event-new') + '.length===1', 'a new GitHub event highlights in the strip');
  }
  await evaluate(visible(activity) + '.find(e=>e.textContent.includes("Old login facts")).click()');
  await assertPage(visible('.map-github-event-copy') + '.some(e=>e.textContent.includes("Old login facts"))', 'the old event detail opens');
  await setSnapshot(newLogin);
  await addEvents([late, { ...standard, key: 'late-message', subject: 'Keep a late ordinary message' }], 'login-one');
  for (const text of ['New login facts', 'Keep ordinary activity', 'Keep a late ordinary message']) {
    await assertPage('document.body.textContent.includes(' + JSON.stringify(text) + ')', 'Activity keeps ' + text);
  }
  await assertPage('!document.body.textContent.includes("Old login facts") && !document.body.textContent.includes("Late reply from old login")',
    'changing logins removes the open old event and rejects a late reply');
  const older = { ...newLogin, github: { ...newLogin.github, events_id: undefined }, recent_events: [] };
  await setSnapshot(older);
  await assertPage('document.body.textContent.includes("New login facts")', 'a missing events ID does not withdraw Activity');
  await addEvents([githubEvent(514, 'legacy', 'Legacy answer')]);
  await assertPage('document.body.textContent.includes("Legacy answer")', 'missing reply metadata keeps legacy behavior');
}

async function screenshot(name) {
  await delay(180);
  const capture = await send('Page.captureScreenshot', { format: 'png' });
  await writeFile(resolve(output, name + '.png'), Buffer.from(capture.data, 'base64'));
}

async function checkDisplayNote() {
  const cases = [];
  const approval = snapshots.off.trouble.find(({ kind }) => kind === 'approval');
  for (const theme of Object.keys(targets)) {
    for (const width of [320, 390, 768, 1440]) {
      for (const alerts of [false, true]) {
        const name = `${theme}-${width}-${alerts ? 'with' : 'without'}-alerts`;
        servedSnapshot = { ...snapshots.off, trouble: alerts ? [approval] : [] };
        await navigate(theme, width);
        const count = alerts ? 1 : 0;
        await waitFor(visible(`.map-questions-entry[aria-label="What needs me ${count}"]`) + '.length===1');
        await waitFor(visible('.bay-alerts-entry, .map-alerts-entry') + `.length===${count}`);
        const mode = await evaluate('Boolean(window.displayModeProof)');
        if (!mode) {
          assert.equal(theme, 'islands');
          assert.equal(await evaluate(visible('.bay-render-note') + '.length'), 0);
          console.log(name, 'no display mode notice in this theme');
          continue;
        }
        // Keep the status in place while the fixture's small scene finishes loading.
        await evaluate(`(() => {
          window.displayModeProof.setOverviewDetail('priority');
          window.displayModeProof.setOverviewDetail = () => {};
        })()`);
        const boxes = await evaluate(`(() => {
          const note = document.querySelector('.bay-render-note');
          const box = (node) => node.getBoundingClientRect().toJSON();
          const selectors = '.bay-header :is(button,summary), .bay-controls button,' +
            '.wm-controls :is(button,summary), .wm-overview h1';
          const controls = [...document.querySelectorAll(selectors)].filter((node) =>
            node.getClientRects().length && node.checkVisibility({ visibilityProperty: true }));
          return { text: note.textContent, note: box(note), height: innerHeight,
            controls: controls.map((node) => ({ label: node.ariaLabel || node.innerText, ...box(node) })) };
        })()`);
        if (width === 390 && process.env.MAP_SCREENSHOTS) await screenshot(name + '-display-note');
        console.log(name, JSON.stringify(boxes));
        const { note, controls, text, height } = boxes;
        assert.equal(text, 'Full: detail prioritizes leads and active figures', name);
        const overlaps = controls.filter((control) =>
          control.left < note.right && control.right > note.left && control.top < note.bottom && control.bottom > note.top);
        if (!note.width || note.left < 0 || note.right > width || note.top < 0 || note.bottom > height || overlaps.length) {
          cases.push({ name, note, overlaps: overlaps.map(({ label }) => label) });
        }
      }
    }
  }
  assert.deepEqual(cases, [], 'the Full notice fits the viewport and clears every header control');
}

async function checkNeedsMeApproval(theme) {
  const approval = snapshots.off.trouble.find(({ kind }) => kind === 'approval');
  servedSnapshot = { ...snapshots.off, trouble: [approval] };
  await navigate(theme, 1440);
  const entry = visible('.map-questions-entry[aria-label="What needs me 1"][data-has-requests]');
  const handoff = visible('.map-questions-alert-handoff button');
  await waitFor(entry + '.some(e=>e.querySelector(".map-questions-count").textContent==="1")');
  if (process.env.MAP_SCREENSHOTS) await screenshot(theme + '-waiting-approval-badge');
  await evaluate(entry + '[0].click()');
  await waitFor(visible('.map-questions-header .map-questions-count') + '.some(e=>e.textContent==="1")');
  await waitFor(handoff + '.some(e=>e.textContent.includes("Approvals and alerts (1)"))');
  if (process.env.MAP_SCREENSHOTS) await screenshot(theme + '-waiting-approval-dialog');
  await evaluate(handoff + '[0].click()');
  await waitFor(visible('.map-commands-task') + '.some(e=>e.textContent.includes("Approve the shop preview"))');
  await assertPage('!document.querySelector(".map-questions-dialog").open', 'opening alerts closes the question dialog');
  servedSnapshot = { ...servedSnapshot, trouble: [] };
  await setSnapshot(servedSnapshot);
  await waitFor(visible('.map-questions-entry[aria-label="What needs me 0"]:not([data-has-requests])') + '.length===1');
  console.log(theme, 'waiting approval badge, dialog, handoff, and count after removal passed');
}

async function checkGitHubAccounts() {
  const shop = { repo: 'example-org/shop', project: projects[0].id, state: 'ok', checked_at: sampled,
    login: 'example-reader', login_source: 'detected' };
  const healthy = { ...snapshots.off, github: { on: true, state: 'ok', repos: [shop] }, trouble: [], prs: [] };
  const cases = [
    ['repository', { on: true, state: 'ok', repos: [
      { ...shop, state: 'no_account', login: null, login_source: null },
      { repo: 'Example-Org/Shop', project: projects[2].id, state: 'no_account' },
      { repo: 'example-org/site', project: projects[1].id, state: 'no_access' },
    ] }, [
      'No GitHub account signed in on this Mac can see example-org/shop.',
      'The GitHub account you chose cannot see example-org/site.',
    ]],
    ['no_login', { on: true, state: 'no_login', repos: [] }, [
      'No GitHub account is signed in on this Mac. Sign in with gh auth login.',
    ]],
    ['no_gh', { on: true, state: 'no_gh', repos: [] }, ['GitHub CLI (gh) is unavailable on this Mac.']],
    ['bad_settings', { on: false, state: 'bad_settings', repos: [] }, [
      'GitHub alerts are off because the settings are invalid. Check GitHub settings on this Mac.',
    ]],
  ];
  for (const color of ['light', 'dark']) {
    await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: color }] });
    for (const theme of Object.keys(targets)) {
      const label = `${theme}-${color}`;
      const islands = theme === 'islands';
      const entry = visible(islands ? '.map-alerts-entry' : '.bay-alerts-entry');
      const close = visible(islands ? '.wm-alert-drawer .wm-clear' : '.bay-drawer button[aria-label="Close"]');
      const directory = visible(islands ? '.wm-drawer-button' : 'button[aria-label="Find teams and agents"]');
      const needs = visible('.map-questions-entry[aria-label="What needs me 0"]:not([data-has-requests])');
      servedSnapshot = { ...healthy, github: cases[0][1] };
      await navigate(theme, 1440);
      await assertPage('matchMedia(' + JSON.stringify(`(prefers-color-scheme: ${color})`) + ').matches', label);
      await waitFor(entry + '.length===1');
      await evaluate(entry + '[0].click()');
      for (const [state, github, texts] of cases) {
        servedSnapshot = { ...healthy, github };
        await setSnapshot(servedSnapshot);
        const actual = visible('.map-commands-task .map-github-row') + '.map(node=>node.textContent)';
        await waitFor('JSON.stringify(' + actual + ')===' + JSON.stringify(JSON.stringify(texts)));
        await waitFor(entry + '.some(node=>node.textContent.endsWith(' + JSON.stringify(`(${texts.length})`) + '))');
        await waitFor(needs + '.length===1');
        if (process.env.MAP_SCREENSHOTS) await screenshot(label + '-github-' + state);
      }
      await evaluate(close + '[0].click()');
      servedSnapshot = healthy;
      await setSnapshot(healthy);
      await waitFor(entry + '.length===0');
      await evaluate(directory + '[0].click()');
      const line = visible('.map-github-directory p') +
        '.filter(node=>node.textContent==="No agent branch has an open pull request.")';
      await waitFor(line + '.length===1');
      if (process.env.MAP_SCREENSHOTS) await screenshot(label + '-github-no-open-prs');
      console.log(label, 'GitHub setup alerts and a healthy empty directory passed');
    }
  }
  await send('Emulation.setEmulatedMedia', { features: [] });
}

async function capturePage(theme, width) {
  servedSnapshot = snapshots.on;
  await navigate(theme, width);
  const isIsland = theme === 'islands';
  const alerts = isIsland ? '.map-alerts-entry' : '.bay-alerts-entry';
  const directory = isIsland ? '.wm-drawer-button' : 'button[aria-label="Find teams and agents"]';
  await waitFor(visible(alerts) + '.some(e=>e.textContent.includes("(5)"))');
  await evaluate('window.panelProof.select(' + JSON.stringify(agentId) + ')');
  await waitFor(visible(linkSelector) + '.length===1');
  await screenshot(theme + '-' + width + '-card');
  await evaluate(visible(alerts) + '[0].click()');
  await waitFor(visible('.map-commands-task') + '.length===5');
  await waitFor('!document.body.innerText.includes("Reading prepared lists")');
  await screenshot(theme + '-' + width + '-alerts');
  if (!isIsland) {
    await evaluate(visible('button[aria-label="Activity"]') + '[0].click()');
    await waitFor(visible('.bay-event-log .map-github-event-heading') + '.length>0');
  } else {
    await evaluate(visible('.wm-alert-drawer .wm-clear') + '[0].click()');
    await evaluate('window.panelProof.inspectEvent(' + JSON.stringify(data.on.recent_events[3]) + ')');
    await waitFor(visible('.wm-detail .map-github-event-copy') + '.length===1');
  }
  await screenshot(theme + '-' + width + '-activity');
  for (const key of ['no_gh', 'no_login', 'access', 'stale']) {
    servedSnapshot = snapshots[key];
    await setSnapshot(servedSnapshot);
    if (!await evaluate(visible('.map-github-directory') + '.length')) await evaluate(visible(directory) + '[0].click()');
    await waitFor(visible('.map-github-directory') + '.length===1');
    await evaluate('document.querySelector(".map-github-directory").scrollIntoView({block:"end"})');
    await screenshot(theme + '-' + width + '-' + key);
  }
  console.log(theme, width, 'captured the real Map panels');
}

try {
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Network.enable');
  await send('Network.setCacheDisabled', { cacheDisabled: true });
  await send('Page.addScriptToEvaluateOnNewDocument', {
    source: 'window.proofNow = ' + Date.parse(sampled) + '; Date.now = () => window.proofNow;',
  });
  if (!accountChecksOnly) await checkDisplayNote();
  if (!displayNoteOnly) await checkGitHubAccounts();
  if (!displayNoteOnly && !accountChecksOnly) {
    for (const theme of Object.keys(targets)) {
      for (const name of Object.keys(expectedFailures)) await checkWiring(theme, name);
      await checkLoginChange(theme);
      console.log(theme, 'card, clock, disabled Activity, focus, and login-change checks passed');
      for (const name of Object.keys(expectedFailures)) {
        mutation = { theme, case: name };
        mutationServed = false;
        await assert.rejects(checkWiring(theme, name), { name: 'AssertionError', message: expectedFailures[name] });
        assert.ok(mutationServed);
        console.log(theme, 'removing', name, 'fails:', expectedFailures[name]);
        mutation = null;
      }
      await checkNeedsMeApproval(theme);
    }
    if (process.env.MAP_SCREENSHOTS) {
      for (const theme of Object.keys(targets)) {
        for (const width of [390, 1440]) await capturePage(theme, width);
      }
    }
  }
  assert.deepEqual(errors, []);
  assert.deepEqual([...external], []);
  console.log('Browser checks passed. Evidence directory: ' + output);
} finally {
  await close();
  server.close();
}
