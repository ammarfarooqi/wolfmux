import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { alertCount, createWorkList, reasonIsValid, taskStatus, workCount } from './commands.mjs';
import { githubAgentCard, githubAlertRow, githubDirectory, githubEventDetails, updateGithubAges } from './github.mjs';

test('reason accepts multiline plain text and counts Unicode code points', () => {
  assert.equal(reasonIsValid('  -First line\nSecond line  '), true);
  assert.equal(reasonIsValid('🟢'.repeat(1000)), true);
  assert.equal(reasonIsValid('🟢'.repeat(1001)), false);
  for (const reason of ['\n  ', '\tUse this', 'line\rnext', 'text\u202E', '\uD800', '\uE000']) {
    assert.equal(reasonIsValid(reason), false);
  }
});

test('What needs me counts questions, approvals and stopped leads in either feed shape', () => {
  const trouble = [{ kind: 'blocked' }, { kind: 'human_ask' }, { kind: 'approval' },
    { kind: 'lead_down' }, { kind: 'human_mail' }];
  assert.equal(workCount({ trouble, blocked: [{}, {}, {}] }), 3);
  assert.equal(workCount({ trouble }), 3);
  assert.equal(workCount({ trouble: [{ kind: 'blocked' }] }), 0);
});

test('an unknown result reads current status from the right project and assignee', () => {
  const first = { id: 'north/default/panel', tasks: [{ id: 't12', status: 'in_progress' }] };
  const second = { id: 'south/default/panel', tasks: [{ id: 't12', status: 'blocked' }] };
  const snapshot = { projects: [
    { teams: [{ agents: [first] }] },
    { teams: [{ agents: [second] }] },
  ], blocked: [{ agent: second.id, task: 't12' }] };
  assert.equal(taskStatus(snapshot, { agent: first.id, task: 't12' }), 'in progress');
  assert.equal(taskStatus(snapshot, { agent: second.id, task: 't12' }), 'blocked');
  assert.equal(taskStatus(snapshot, { agent: first.id, task: 't13' }), 'unknown');
});

function workListDocument(t) {
  function element(tag) {
    const listeners = {};
    return {
      tag, children: [], textContent: '', attrs: {}, dataset: {},
      append(...children) { this.children.push(...children); },
      prepend(...children) { this.children.unshift(...children); },
      replaceChildren(...children) { this.children = children; },
      addEventListener(event, callback) { listeners[event] = callback; },
      send(event) { listeners[event](); },
      contains() { return false; },
      querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; },
      querySelectorAll(selector) {
        const match = selector === '[data-github-age]' ? (node) => 'githubAge' in node.dataset :
          (node) => node.tag === selector;
        return descendants(this).filter(match);
      },
      set innerHTML(_) { throw new Error('The renderer must set plain text'); },
      setAttribute(name, value) { this.attrs[name] = value; },
      removeAttribute(name) { delete this.attrs[name]; },
      toggleAttribute(name, force) {
        if (force) this.attrs[name] = '';
        else delete this.attrs[name];
      },
      remove() {},
    };
  }
  function descendants(node) {
    return node.children.filter((child) => typeof child !== 'string').flatMap((child) => [child, ...descendants(child)]);
  }
  const find = (node, predicate) => [node, ...descendants(node)].find(predicate);
  const doc = Object.getOwnPropertyDescriptor(globalThis, 'document');
  Object.defineProperty(globalThis, 'document', {
    configurable: true, value: { activeElement: null, head: element('head'), createElement: element,
      createElementNS: (_ns, tag) => element(tag) },
  });
  t.after(() => {
    if (doc) Object.defineProperty(globalThis, 'document', doc);
    else delete globalThis.document;
  });
  if (!globalThis.ResizeObserver) {
    globalThis.ResizeObserver = class {
      observe() {}
      disconnect() {}
    };
    t.after(() => { delete globalThis.ResizeObserver; });
  }
  return { element, find };
}

const { on: githubFixture } = JSON.parse(readFileSync(new URL('../../../../../tests/map/github-snapshot.json', import.meta.url)));
const hostileTitle = '<img src="https://example.invalid/image" onerror="alert(1)"> & text';
const githubPR = { ...githubFixture.prs[0], title: hostileTitle };
const githubAlert = { ...githubFixture.trouble[0], text: hostileTitle };
const githubEvent = { ...githubFixture.recent_events.find((event) => event.number === githubPR.number), subject: hostileTitle };
const githubSnapshot = { ...githubFixture, prs: [githubPR], trouble: [githubAlert], projects: [] };

const waitingApproval = { kind: 'approval', text: 'Waiting for permission' };
const stoppedLead = { kind: 'lead_down', text: 'Lead is stopped' };
const question = { project: 'shop', id: 'm1', digest: 'a'.repeat(64), body: 'Which option?' };
const badgeCases = [
  { name: 'one approval', trouble: [waitingApproval], expected: '1' },
  { name: 'an answered approval', trouble: [waitingApproval], after: [], expected: '0' },
  { name: 'a stopped lead', trouble: [stoppedLead], expected: '1' },
  { name: 'one question and one approval', trouble: [{ kind: 'human_ask' }, waitingApproval], asks: [question], expected: '2' },
  { name: 'a blocked task and a GitHub alert', trouble: [{ kind: 'blocked' }, githubAlert], expected: '0' },
  { name: 'a truncated question list and one approval', trouble: [waitingApproval], asks: [question], more: true, expected: '2+' },
];

for (const { name, trouble, after, asks = [], more = false, expected } of badgeCases) {
  test('What needs me badge, dialog count, and name agree for ' + name, async (t) => {
    const { find } = workListDocument(t);
    const view = createWorkList({ readAsks: async () => ({ asks, more }) });
    t.after(() => view.dispose());
    const badge = () => find(view.questions.entry, (node) => node.className === 'map-questions-count').textContent;
    const header = () => find(view.questions.dialog, (node) => node.className === 'map-questions-count').textContent;
    assert.equal(badge(), '—');
    assert.equal(header(), '—');
    assert.equal(view.questions.entry.attrs['aria-label'], 'What needs me not known yet');
    view.snapshot({ ...githubSnapshot, trouble });
    assert.equal(badge(), '—', 'an unloaded questions feed still shows a dash');
    view.questions.setActive(true);
    await new Promise((resolve) => setImmediate(resolve));
    if (after) {
      assert.equal(badge(), '1', 'the badge showed the approval before it was answered');
      view.snapshot({ ...githubSnapshot, trouble: after });
    }
    assert.equal(badge(), expected);
    assert.equal(header(), expected);
    assert.equal(view.questions.entry.attrs['aria-label'], 'What needs me ' + expected);
    assert.equal(Object.hasOwn(view.questions.entry.attrs, 'data-has-requests'), expected !== '0');
  });
}

test('What needs me stays unknown if questions arrive before the first snapshot', async (t) => {
  const { find } = workListDocument(t);
  const view = createWorkList({ readAsks: async () => ({ asks: [question], count: 1 }) });
  t.after(() => view.dispose());
  view.questions.setActive(true);
  await new Promise((resolve) => setImmediate(resolve));
  const badge = find(view.questions.entry, (node) => node.className === 'map-questions-count');
  assert.equal(badge.textContent, '—');
  view.snapshot({ ...githubSnapshot, trouble: [waitingApproval] });
  assert.equal(badge.textContent, '2');
});

test('all GitHub rows keep hostile titles as text and require their own exact PR URL', (t) => {
  const { find } = workListDocument(t);
  const renders = (url) => [
    githubAgentCard(githubSnapshot.github, [{ ...githubPR, url }]),
    githubDirectory({ ...githubSnapshot, prs: [{ ...githubPR, url }] }),
    githubAlertRow({ ...githubAlert, url }, githubSnapshot),
    githubEventDetails({ ...githubEvent, url }, githubSnapshot),
  ];
  for (const view of renders(githubPR.url)) {
    assert.ok(find(view, (node) => node.textContent.includes(hostileTitle)));
    assert.equal(view.querySelector('img'), null);
    const link = view.querySelector('a');
    assert.equal(link?.href, githubPR.url);
    assert.equal(link?.target, '_blank');
    assert.equal(link?.rel, 'noopener');
  }
  for (const url of [undefined, githubPR.url.replace('github.com', 'example.invalid'),
    githubPR.url.replace('https:', 'http:'), githubPR.url.replace('github.com', 'user@github.com'),
    githubPR.url.replace('github.com', 'github.com:443'), githubPR.url + '?x=1', githubPR.url + '#x',
    githubPR.url.replace('/101', '/102'), githubPR.url.replace('/shop/', '/site/')]) {
    for (const view of renders(url)) assert.equal(view.querySelector('a'), null, String(url));
  }
});

test('GitHub copy uses assigned names, supports underscore owners, and separates the status rows', (t) => {
  const { find } = workListDocument(t);
  const projects = [{ id: githubPR.project, teams: [{ id: githubPR.team, name: 'Lantern',
    agents: [{ id: githubPR.agent, role: 'shore' }] }] }];
  const repo = 'some_owner/shop';
  const url = `https://github.com/${repo}/pull/${githubPR.number}`;
  const pr = { ...githubPR, repo, url };
  const snapshot = { ...githubSnapshot, projects, prs: [pr] };
  const card = githubAgentCard(snapshot.github, [pr]);
  assert.deepEqual(card.querySelectorAll('dt').map(({ textContent }) => textContent), ['Checks', 'Review', 'Merge']);
  assert.match(card.querySelectorAll('dd')[0].textContent, /^2 checks failed/);
  assert.equal(card.querySelector('a').href, url);

  const alert = githubAlertRow({ ...githubAlert, repo, url }, snapshot);
  assert.ok(find(alert, (node) => node.textContent === 'Lantern · shore'));
  assert.equal(find(alert, (node) => node.textContent.includes(githubPR.agent)), undefined);
  assert.equal(alert.querySelector('a').href, url);

  const unmatched = githubAlertRow({ ...githubAlert, agent: null }, snapshot);
  assert.ok(find(unmatched, (node) => node.textContent === 'shop · no agent linked'));
  const details = githubEventDetails(githubEvent, snapshot);
  assert.match(details.querySelector('strong').textContent, /^Checks failed · #101$/);
  assert.ok(find(details, (node) => node.textContent.includes('Lantern · shore · ' + hostileTitle)));
  assert.equal(find(details, (node) => node.textContent.includes(githubPR.agent)), undefined);
});

test('the directory keeps a PR under its project when the linked agent is absent', (t) => {
  const { find } = workListDocument(t);
  const projects = [{ id: githubPR.project, name: 'Shop', teams: [] }];
  const directory = githubDirectory({ ...githubSnapshot, projects });
  const project = find(directory, (node) => node.className === 'map-github-project');
  assert.ok(find(project, (node) => node.tag === 'h4' && node.textContent === 'Shop'));
  assert.ok(find(project, (node) => node.textContent === 'Pull requests · no agent linked'));
  assert.ok(find(project, (node) => node.textContent === hostileTitle));
  projects[0].teams = [{ agents: [{ id: githubPR.agent }] }];
  assert.equal(find(githubDirectory({ ...githubSnapshot, projects }), (node) => node.textContent === hostileTitle), undefined);
});

test('the directory states each read problem once and keeps dated last-known facts', (t) => {
  const { find } = workListDocument(t);
  const aged = { ...githubFixture, projects: [] };
  const directory = githubDirectory(aged);
  const misses = directory.querySelectorAll('p').filter((node) => node.textContent === 'Could not reach GitHub');
  assert.equal(misses.length, 1);
  assert.ok(find(directory, (node) => node.textContent.startsWith('Last known · Open · Checks passed')));
  assert.ok(find(directory, (node) => node.dateTime === githubFixture.prs.at(-1).checked_at && node.title));
  assert.ok(find(directory, (node) => node.textContent === 'No access to this repository'));
  for (const [state, expected] of [['no_gh', 'GitHub CLI (gh) is unavailable'], ['no_login', 'GitHub login is unavailable']]) {
    const feature = githubDirectory({ ...aged, prs: [], github: { ...aged.github, state } });
    assert.equal(feature.querySelectorAll('p').length, 1);
    assert.equal(feature.querySelector('p').textContent, expected);
  }
});

test('an expired sign-in is named in the directory and the last facts keep their age', (t) => {
  const { find } = workListDocument(t);
  const repo = { ...githubFixture.github.repos[0], state: 'expired', refused_login: 'old-reader' };
  const prs = githubFixture.prs.filter((pr) => pr.repo === repo.repo && pr.project === repo.project);
  assert.ok(prs.length);
  const directory = githubDirectory({ ...githubFixture, projects: [], prs, github: { ...githubFixture.github, repos: [repo] } });
  assert.ok(find(directory, (node) =>
    node.textContent.startsWith('The GitHub sign-in of old-reader has expired. Run gh auth login on this Mac.')));
  assert.ok(find(directory, (node) => node.textContent.startsWith('Last known · ')));
});

test('the directory names an expired sign-in alongside current pull requests', (t) => {
  const { find } = workListDocument(t);
  const repo = { ...githubFixture.github.repos[0], state: 'ok', refused_login: 'old-reader' };
  const prs = githubFixture.prs.filter((pr) => pr.repo === repo.repo && pr.project === repo.project);
  assert.ok(prs.length);
  const directory = githubDirectory({ ...githubFixture, projects: [], prs, github: { ...githubFixture.github, repos: [repo] } });
  assert.ok(find(directory, (node) =>
    node.textContent === 'The GitHub sign-in of old-reader has expired. Sign in again on this Mac.'));
  assert.ok(!find(directory, (node) => node.textContent.startsWith('Last known · ')));
});

test('GitHub setup problems have one plain alert per cause and no human-work count', (t) => {
  const { element, find } = workListDocument(t);
  const view = createWorkList({ read: async () => ({ recent: [] }), readAsks: async () => ({ asks: [] }) });
  t.after(() => view.dispose());
  const host = element('main');
  view.mount(host);
  const misses = [
    { repo: 'example-org/shop', state: 'no_account' },
    { repo: 'Example-Org/Shop', state: 'no_account' },
    { repo: 'example-org/site', state: 'no_access' },
    { repo: 'example-org/docs', state: 'expired', refused_login: 'old-reader' },
    { repo: 'example-org/tools', state: 'expired', refused_login: 'old-reader' },
    { repo: 'example-org/api', state: 'expired', refused_login: '<b>x</b>' },
    { repo: 'example-org/web', state: 'expired' },
    { repo: 'example-org/one', state: 'ok', refused_login: 'first-reader' },
    { repo: 'example-org/two', state: 'ok', refused_login: 'first-reader' },
  ];
  for (const [github, expected] of [
    [{ on: true, state: 'ok', repos: misses }, [
      'No GitHub account signed in on this Mac can see example-org/shop.',
      'The GitHub account you chose cannot see example-org/site.',
      'The GitHub sign-in of old-reader has expired. Run gh auth login on this Mac.',
      'The GitHub sign-in of <b>x</b> has expired. Run gh auth login on this Mac.',
      'A GitHub sign-in has expired. Run gh auth login on this Mac.',
      'The GitHub sign-in of first-reader has expired. Sign in again on this Mac.',
    ]],
    [{ on: true, state: 'no_login', repos: misses }, [
      'No GitHub account is signed in on this Mac. Sign in with gh auth login.',
    ]],
    [{ on: true, state: 'no_gh', repos: [] }, ['GitHub CLI (gh) is unavailable on this Mac.']],
    [{ on: false, state: 'bad_settings', repos: [] }, [
      'GitHub alerts are off because the settings are invalid. Check GitHub settings on this Mac.',
    ]],
    [{ on: false, state: 'off', repos: misses }, []],
  ]) {
    const snapshot = { trouble: [], projects: [], prs: [], github };
    view.snapshot(snapshot);
    const cards = host.children[0].children.filter((node) => node.className === 'map-commands-task');
    assert.equal(workCount(snapshot), 0, github.state);
    assert.equal(alertCount(snapshot), expected.length, github.state);
    assert.equal(cards.length, expected.length, github.state);
    expected.forEach((text, index) => assert.ok(find(cards[index], (node) => node.textContent === text), text));
  }
});

test('GitHub Directory distinguishes a healthy read with no agent pull requests from an access failure', (t) => {
  const { find } = workListDocument(t);
  const snapshot = { ...githubSnapshot, prs: [], github: { ...githubSnapshot.github,
    repos: [{ ...githubSnapshot.github.repos[0], state: 'ok' }] } };
  const empty = (github) => find(githubDirectory({ ...snapshot, github }),
    (node) => node.textContent === 'No agent branch has an open pull request.');
  assert.ok(empty(snapshot.github));
  assert.equal(empty({ ...snapshot.github, repos: [{ ...snapshot.github.repos[0], state: 'no_account' }] }), undefined);
});

test('the drawer renders approvals before PR alerts and updates retained data when a read fails', (t) => {
  const { element, find } = workListDocument(t);
  t.mock.timers.enable({ apis: ['Date'], now: Date.parse(githubPR.checked_at) });
  const view = createWorkList({ read: async () => ({ recent: [] }), readAsks: async () => ({ asks: [] }) });
  t.after(() => view.dispose());
  const host = element('main');
  view.mount(host);
  const approval = { kind: 'approval', text: 'Waiting for a person' };
  const snapshot = { ...githubSnapshot, trouble: [githubAlert, approval],
    github: { ...githubSnapshot.github, repos: githubSnapshot.github.repos.slice(0, 1) } };
  view.snapshot(snapshot);
  const cards = () => host.children[0].children.filter((node) => node.className === 'map-commands-task');
  assert.equal(cards().length, 2);
  assert.ok(find(cards()[0], (node) => node.textContent === approval.text));
  assert.ok(find(cards()[1], (node) => node.textContent === hostileTitle));
  const aged = () => cards()[1].querySelector('[data-github-age]');
  assert.equal(aged()?.textContent, 'Checked just now');
  updateGithubAges(host, Date.parse(githubPR.checked_at) + 181_000);
  assert.equal(aged().textContent, 'Last checked 3 min ago');

  for (const [state, expected, notice] of [
    ['unreachable', 'Could not reach GitHub'], ['limited', 'GitHub rate limit reached'],
    ['no_gh', 'GitHub CLI (gh) is unavailable', 'GitHub CLI (gh) is unavailable on this Mac.'],
    ['no_login', 'GitHub login is unavailable', 'No GitHub account is signed in on this Mac. Sign in with gh auth login.'],
  ]) {
    const github = notice ? { ...snapshot.github, state, repos: [] } : {
      ...snapshot.github, repos: [{ ...snapshot.github.repos[0], state }],
    };
    view.snapshot({ ...snapshot, github });
    assert.equal(Boolean(find(cards()[1], (node) => node.textContent.includes(expected))), !notice);
    if (notice) assert.ok(find(cards()[2], (node) => node.textContent === notice));
    assert.ok(find(cards()[1], (node) => node.textContent.includes('2 checks failed · Merge conflict')));
    const card = githubAgentCard(github, [githubPR]);
    assert.ok(find(card, (node) => node.textContent === expected));
    updateGithubAges(card, Date.parse(githubPR.checked_at) + 480_000);
    assert.equal(card.querySelector('[data-github-age]')?.textContent, 'Last checked 8 min ago');
  }
});

const blockedTask = { project: 'north', team: 'north/default', agent: 'north/default/panel',
  task: 't12', since: '2026-12-29T09:30:00Z', title: 'Review the chart', agent_running: false };

test('blocked cards and their unblock controls are inside one initially closed fold', (t) => {
  const { element, find } = workListDocument(t);
  const view = createWorkList({ read: async () => ({ waiting: null, recent: [] }) });
  t.after(() => view.dispose());
  const host = element('main');
  view.mount(host);
  const blocked = [blockedTask];
  view.snapshot({ blocked, trouble: [{ kind: 'blocked' }] });
  const fold = find(host, (node) => node.textContent === 'Waiting on others (1)');
  assert.equal(fold?.attrs['aria-expanded'], 'false');
  assert.ok(find(host, (node) => node.textContent === 'Nothing needs you right now.'));
  const taskGroup = () => find(host, (node) => node.id === fold.attrs['aria-controls']);
  assert.ok(taskGroup().hidden);
  fold.send('click');
  view.snapshot({ blocked, trouble: [{ kind: 'human_ask', subject: 'Which chart?', task: 't12' }] });
  assert.equal(find(host, (node) => node.textContent === fold.textContent).attrs['aria-expanded'], 'true');
  assert.equal(taskGroup().hidden, false);
  assert.ok(find(taskGroup(), (node) => node.textContent === blockedTask.title));
  assert.ok(find(host, (node) => node.textContent === 'Which chart?'));
  const warning = () => find(taskGroup(), (node) => node.textContent.includes('nobody is working on it'));
  assert.equal(warning(), undefined);
  const tick = find(taskGroup(), (node) => node.type === 'checkbox');
  tick.checked = true;
  tick.send('change');
  assert.ok(warning());
  const reason = () => find(taskGroup(), (node) => node.tag === 'textarea');
  reason().value = 'An unsent reason';
  reason().send('input');
  find(host, (node) => node.textContent === fold.textContent).send('click');
  assert.ok(taskGroup().hidden);
  assert.equal(view.hasUnsentText(), true);
  find(host, (node) => node.textContent === fold.textContent).send('click');
  reason().value = '';
  reason().send('input');
  assert.equal(view.hasUnsentText(), false);
});

test('a hung POST aborts, restores polling, and retries with the same list id', async (t) => {
  const { element, find } = workListDocument(t);
  const settle = async () => { for (let turn = 0; turn < 4; turn += 1) await Promise.resolve(); };
  t.mock.timers.enable({ apis: ['setTimeout'] });

  const sent = [];
  const row = { ...blockedTask, agent_running: true };
  let reads = 0;
  let waiting = null;
  const view = createWorkList({
    async read() { reads += 1; return { waiting, recent: [] }; },
    async submit(payload, signal) {
      sent.push({ payload, signal });
      if (sent.length === 1) return new Promise(() => {});
      waiting = { id: payload.id, state: 'waiting', check: '4821',
        items: [{ ...row, ...payload.items[0], state: 'waiting' }] };
      return { list: waiting };
    },
  });
  t.after(() => view.dispose());
  const host = element('main');
  const prepare = () => find(host, (node) => node.tag === 'button' && node.textContent === 'Prepare');
  view.mount(host);
  view.snapshot({ blocked: [row], projects: [], trouble: [] });
  view.afterDrawer(true);
  await settle();

  find(host, (node) => node.textContent === 'Waiting on others (1)').send('click');
  const tick = find(host, (node) => node.type === 'checkbox');
  tick.checked = true;
  tick.send('change');
  const reason = find(host, (node) => node.tag === 'textarea');
  reason.value = 'Use the December chart.';
  reason.send('input');
  prepare().send('click');
  assert.equal(prepare().disabled, true);
  t.mock.timers.tick(9_999);
  assert.equal(sent[0].signal.aborted, false);
  assert.equal(reads, 1);

  t.mock.timers.tick(1);
  await settle();
  assert.equal(sent[0].signal.aborted, true);
  assert.equal(prepare().disabled, false);
  assert.ok(find(host, (node) => node.textContent === 'The map did not answer in time. Try again.'));
  assert.equal(reads, 2);
  t.mock.timers.tick(2500);
  await settle();
  assert.equal(reads, 3);

  prepare().send('click');
  await settle();
  assert.deepEqual(sent[1].payload, sent[0].payload);
  assert.ok(find(host, (node) => node.textContent === 'Check number 4821'));
});

async function preparedInTheApp(t, answers) {
  const { element, find } = workListDocument(t);
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const asked = [];
  globalThis.webkit = { messageHandlers: { confirmAnswers: { async postMessage(body) {
    asked.push(body);
    return answers[body];
  } } } };
  t.after(() => { delete globalThis.webkit; });
  const settle = async () => { for (let turn = 0; turn < 12; turn += 1) await Promise.resolve(); };
  const row = { ...blockedTask, agent_running: true };
  const store = { waiting: null, recent: [] };
  const list = (id, state, itemState = state) => ({ id, state, check: '4821',
    items: [{ ...row, reason: 'Go on.', state: itemState }] });
  const view = createWorkList({
    async read() { return { ...store }; },
    async submit(payload) {
      store.id = payload.id;
      store.waiting = list(payload.id, 'waiting');
      return { list: store.waiting };
    },
  });
  t.after(() => view.dispose());
  const host = element('main');
  const shows = (text) => find(host, (node) => node.textContent.includes(text));
  const press = (text) => find(host, (node) => node.tag === 'button' && node.textContent === text).send('click');
  const poll = async () => { t.mock.timers.tick(2500); await settle(); };
  view.mount(host);
  view.snapshot({ blocked: [row], projects: [], trouble: [] });
  view.afterDrawer(true);
  await settle();
  find(host, (node) => node.textContent === 'Waiting on others (1)').send('click');
  const tick = find(host, (node) => node.type === 'checkbox');
  tick.checked = true;
  tick.send('change');
  const reason = find(host, (node) => node.tag === 'textarea');
  reason.value = 'Go on.';
  reason.send('input');
  press('Prepare');
  await settle();
  return { asked, list, poll, press, settle, shows, store };
}

test('with a key set up, the app confirms a list and the page names no Terminal', async (t) => {
  const page = await preparedInTheApp(t, { state: 'ready', open: 'ready' });
  for (const text of ['Terminal', 'Copy command', 'map confirm']) assert.equal(page.shows(text), undefined, text);
  assert.equal(page.asked.includes('open'), false);
  page.press('Confirm with Touch ID');
  await page.settle();
  assert.equal(page.asked.at(-1), 'open');
});

test('without a key the page says how to set up Touch ID and keeps the word in the terminal', async (t) => {
  const page = await preparedInTheApp(t, { state: 'setup' });
  assert.ok(page.shows('choose Set Up Touch ID'));
  assert.ok(page.shows('Copy command'));
  assert.equal(page.shows('Confirm with Touch ID'), undefined);
});

test('an app that gives no answer leaves the terminal way', async (t) => {
  const page = await preparedInTheApp(t, {});
  assert.ok(page.shows('Copy command'));
  assert.equal(page.shows('Touch ID'), undefined);
});

test('the parts of a split list stay the own list, and a failed part stays in view', async (t) => {
  const page = await preparedInTheApp(t, { state: 'ready', open: 'ready' });
  const { list, store } = page;
  const [one, two] = [store.id + '-0a0a0a0a0a0a', store.id + '-0b0b0b0b0b0b'];
  store.recent = [list(store.id, 'finished', 'done')];
  store.waiting = list(one, 'waiting');
  await page.poll();
  assert.ok(page.shows('Confirm with Touch ID'));
  assert.equal(page.shows('Another list is waiting'), undefined);

  // Both ended between two looks: the newest comes first.
  store.recent = [list(two, 'finished', 'done'), list(one, 'finished', 'failed'), ...store.recent];
  store.waiting = null;
  await page.poll();
  assert.ok(page.shows('Results'));
  assert.ok(page.shows('Failed'));

  // A second part that went wrong stands beside the first.
  store.recent = [list(two, 'refused', 'not_run'), ...store.recent.slice(1)];
  await page.poll();
  assert.ok(page.shows('Failed'));
  assert.ok(page.shows('Did not run'));

  store.waiting = list('f'.repeat(32), 'waiting');
  await page.poll();
  assert.ok(page.shows('Another list is waiting'));
});

test('a page that did not prepare the split list keeps its failed part in view too', async (t) => {
  const page = await preparedInTheApp(t, { state: 'ready' });
  const { list, store } = page;
  const [first, part] = ['e'.repeat(32), 'e'.repeat(32) + '-0a0a0a0a0a0a'];
  store.recent = [list(store.id, 'finished', 'done')];
  store.waiting = list(first, 'waiting');
  await page.poll();
  assert.ok(page.shows('Another list is waiting'));
  store.recent = [list(first, 'finished', 'failed'), ...store.recent];
  store.waiting = list(part, 'waiting');
  await page.poll();
  store.recent = [list(part, 'finished', 'done'), ...store.recent];
  store.waiting = null;
  await page.poll();
  assert.ok(page.shows('Failed'));
});
