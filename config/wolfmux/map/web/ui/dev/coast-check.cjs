// Test a joined web directory with the opt-in Coast panel and a fake HTTP API.
// Usage: node coast-check.cjs WEB_DIR SCREENSHOTS [CAPTURED_SNAPSHOT_JSON]
// Run only the captured-data screenshots by setting COAST_CAPTURE_ONLY=1.
// Check the mounted Rules screen and capture its layouts with COAST_RULES_ONLY=1.
// Check the designer's strip layout and label clearance with COAST_MOTION_LAYOUT=1.
const assert = require('node:assert/strict');
const { readFile, mkdir } = require('node:fs/promises');
const { extname, join, resolve, sep } = require('node:path');
const { chromium } = require('playwright');

const web = resolve(process.argv[2]);
const output = resolve(process.argv[3]);
const capture = process.argv[4];
const motionLayout = Boolean(process.env.COAST_MOTION_LAYOUT);
const origin = 'http://127.0.0.1:8841';
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const now = new Date().toISOString();
const fiveDaysAgo = new Date(Date.parse(now) - 5 * 86400000).toISOString();

function team(project, name, state, roles) {
  const id = project + '/' + name;
  return {
    id, name, state, is_hub: project === 'shoal', founder: null,
    counts: { open: 1, in_progress: 1, blocked: 0, review: 0, done_today: 2 },
    focus: { id: 't1', title: 'Set the channel marks', agent: id + '/keeper' },
    agents: roles.map(([role, kind, processState]) => ({
      id: id + '/' + role, role, kind, state: processState, model: 'Claude Sonnet',
      branch: 'coast/marks', context_percent: 48, cpu_percent: 3.5, rss_kb: 20480, wrote_at: now,
      tasks: [{ id: 't1', class: 'design', status: 'in_progress', title: 'Set the channel marks', since: now }],
      approval: role === 'keeper' ? { since: now } : null,
    })),
  };
}

const first = team('shoal', 'Chart House', 'running', [
  ['keeper', 'lead', 'running'], ['reader', 'worker', 'running'], ['rigger', 'worker', 'stopped'],
]);
const second = team('bay', 'Chart House', 'orphaned', [
  ['lead', 'lead', 'stopped'], ['surveyor', 'worker', 'running'],
]);
const [keeper, reader] = first.agents;
keeper.tasks = [];
const surveyor = second.agents.find(({ role }) => role === 'surveyor');
const rigger = first.agents.find(({ role }) => role === 'rigger');
rigger.tasks = [
  { id: 't2', status: 'in_progress', title: 'Recheck the channel markers', since: fiveDaysAgo },
  { class: 'reading', status: 'blocked', title: 'Read the channel chart', since: now },
];
const answerAt = new Date(Date.parse(now) - 14000).toISOString();
const workAnswers = new Map([
  [reader.id, {
    agent: reader.id, at: answerAt,
    doing: { kind: 'editing', text: 'Editing <coastal-note> & flags', at: answerAt },
    steps: [
      { kind: 'testing', text: 'Running tests', at: answerAt, result: 'passed' },
      { kind: 'reading', text: 'Reading harbor.py', at: fiveDaysAgo },
    ],
    produced: {
      files: ['harbor.py', 'lantern.js'], files_count: 3, commits_ahead: 2,
      last_test: { result: 'passed', at: answerAt }, uncommitted_only: false,
    },
    sent: { who: 'human', what: 'question', title: 'Where is the mark?', at: answerAt },
    received: { who: keeper.id, what: 'message', title: 'Charts & bearings', at: answerAt },
  }],
  [keeper.id, {
    agent: keeper.id, at: answerAt,
    doing: { kind: 'finished', text: 'Finished its turn', at: answerAt },
    steps: [
      ...Array.from({ length: 3 }, () => ({ kind: 'running', text: 'Running a command', at: answerAt })),
      { kind: 'testing', text: 'Running tests', at: answerAt },
      { kind: 'running', text: 'Running a command', at: answerAt },
    ],
    produced: { files: [], files_count: 2, commits_ahead: null, last_test: null, uncommitted_only: true },
    sent: { who: reader.id, what: 'message', title: 'Check the buoy', at: answerAt },
    received: { who: 'wolfmux', what: 'report', title: 'Briefing is ready', at: answerAt },
    open: {
      mail: 2, mail_items: [{ who: reader.id, what: 'question', title: 'Open briefing question', at: answerAt }],
      asks: 2, ask_items: [
        { who: 'human', title: 'Confirm the mooring', at: answerAt, direction: 'waits_for' },
        { who: reader.id, title: 'Check the channel marker', at: answerAt, direction: 'asked' },
      ],
    },
  }],
  [surveyor.id, { agent: surveyor.id, at: answerAt, doing: null, steps: [], produced: null, sent: null, received: null }],
]);
const seededEvents = Array.from({ length: 7 }, (_, index) => ({
  key: 'history-' + index, kind: index === 6 ? 'task_assigned' : 'message',
  at: new Date(Date.parse(now) - (8 - index) * 60000).toISOString(),
  from: keeper.id, to: reader.id, task: index === 6 ? 't7' : null,
  subject: 'Fwd: m40 Note ' + index, title: 'Note ' + index, what: index === 6 ? 'task' : 'message',
}));
const snapshot = {
  at: now, stale_seconds: 0, problems: [], recent_events: seededEvents,
  projects: [{ id: 'shoal', teams: [first] }, { id: 'bay', teams: [second] }],
  trouble: [
    { kind: 'approval', agent: keeper.id, team: first.id, text: 'Keeper requests permission', since: now, count: null },
    { kind: 'blocked', agent: reader.id, team: first.id, text: 'Reader needs charts', since: now, count: null },
    { kind: 'lead_down', agent: null, team: second.id, text: 'Lead is stopped', since: now, count: null },
    { kind: 'human_mail', agent: null, team: first.id, text: 'Unread mail', since: now, count: 3 },
  ],
};
const provisional = {
  ...snapshot,
  projects: snapshot.projects.map((project) => ({
    ...project,
    teams: project.teams.map((entry) => ({
      ...entry,
      state: null, counts: null, focus: null,
      agents: entry.agents.map((agent) => ({ ...agent, state: null, context_percent: null, wrote_at: null })),
    })),
  })),
  trouble: [], problems: [{ project: null, what: 'Live state is still being read.' }],
};

const blockedCases = [
  { project: 'shoal', team: first.id, agent: reader.id, task: 't12', title: 'Review the channel chart',
    since: now, why: 'Which chart edition should we use?', agent_running: true },
  { project: 'bay', team: second.id, agent: surveyor.id, task: 't12', title: 'Check the west markers',
    since: fiveDaysAgo, why: 'Waiting for the field notes.', agent_running: false },
  { project: 'bay', team: null, agent: null, task: 't13', title: 'Check the tide tables',
    since: fiveDaysAgo, why: '', agent_running: null },
];

const unblockSnapshot = {
  ...snapshot,
  projects: snapshot.projects.map((project) => ({
    ...project,
    teams: project.teams.map((team) => ({
      ...team,
      agents: team.agents.map((agent) => {
        const block = blockedCases.find(({ agent: assignee }) => assignee === agent.id);
        return block ? { ...agent, tasks: [{ id: block.task, status: 'blocked', title: block.title, since: block.since }] } : agent;
      }),
    })),
  })),
  blocked: blockedCases,
  trouble: [...snapshot.trouble, { kind: 'human_ask', subject: 'Which harbor should open first?', asker: keeper.id, since: now }],
};

async function mockApi(page, initial, { live = false, answers = workAnswers } = {}) {
  let sample = initial;
  let commands = { waiting: null, recent: [] };
  let commandReply;
  const events = [];
  const requests = [];
  const errors = new Map();
  const held = new Map();
  const commandRequests = [];
  await page.route(origin + '/**', async (route) => {
    const url = new URL(route.request().url());
    if (url.pathname === '/api/snapshot') return route.fulfill({ json: sample });
    if (url.pathname === '/api/asks') {
      const asks = sample.trouble.filter(({ kind }) => kind === 'human_ask').map((row) => ({
        project: row.team?.split('/')[0] ?? 'shoal', id: row.id ?? 'm1', digest: '4'.repeat(64),
        asker: row.asker?.split('/').at(-1), at: row.since, tier: 'human', task: row.task ?? '', task_state: '',
        subject: row.subject, body: row.subject,
      }));
      return route.fulfill({ json: { asks, receipts: [], count: asks.length, more: false, unread: [],
        refused_characters: [[0, 9], [11, 31], [127, 159], [847, 847]] } });
    }
    if (url.pathname === '/api/commands') {
      const request = route.request();
      const method = request.method();
      const body = method === 'POST' ? request.postDataJSON() : null;
      commandRequests.push({ method, body, key: request.headers()['x-wolfmux-map-key'] });
      if (body) return route.fulfill(commandReply(body));
      return route.fulfill({ json: commands });
    }
    if (url.pathname === '/api/events') {
      const after = Number(url.searchParams.get('after') ?? events.length);
      return route.fulfill({ json: { cursor: String(events.length), received_at: now, events: events.slice(after) } });
    }
    if (live && url.pathname === '/api/live') {
      return route.fulfill({ json: { agent: url.searchParams.get('agent'), at: now, lines: ['Fixture agent screen'] } });
    }
    if (url.pathname === '/api/chat') return route.fulfill({ json: { messages: [], more: false } });
    if (url.pathname === '/api/agent') {
      const id = url.searchParams.get('agent');
      requests.push({ id, method: route.request().method(), key: route.request().headers()['x-wolfmux-map-key'] });
      const pending = held.get(id)?.shift();
      const status = pending ? await pending : errors.get(id) ?? (answers.has(id) ? 200 : 404);
      return status === 200 ? route.fulfill({ json: answers.get(id) }) : route.fulfill({ status });
    }
    const file = resolve(web, url.pathname === '/' ? 'index.html' : url.pathname.replace(/^\/assets\//, ''));
    const contentType = mime[extname(file)];
    if (!file.startsWith(web + sep) || !contentType) return route.fulfill({ status: 404 });
    return route.fulfill({ path: file, contentType });
  });
  return {
    update(value) { sample = value; },
    commands(value) { commands = value; },
    onCommand(callback) { commandReply = callback; },
    commandRequests,
    event(value) { events.push(value); },
    fail(id, status) { errors.set(id, status); },
    hold(id) {
      let respond;
      const pending = new Promise((resolve) => { respond = resolve; });
      const queue = held.get(id) ?? [];
      queue.push(pending);
      held.set(id, queue);
      return respond;
    },
    requests,
  };
}

async function open(page) {
  await page.goto(origin + '/?theme=archipelago#key=generated-fixture');
  await page.locator('.bay-brand').waitFor();
}

async function refresh(page) {
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
}

async function checkControlIdentity(browser) {
  const page = await browser.newPage();
  try {
    await mockApi(page, snapshot);
    await page.route(origin + '/control-identity', (route) => route.fulfill({
      contentType: 'text/html', body: '<!doctype html><body></body>',
    }));
    await page.goto(origin + '/control-identity');
    const trace = await page.evaluate(async (sample) => {
      const { createPanel } = await import('/assets/themes/coast/panel.js');
      const panel = createPanel(document.body, {
        requestCommands: async () => ({ waiting: null, recent: [] }),
        submitCommands: async () => ({}),
        requestAsks: async () => ({ asks: [], unread: [], more: false }),
      });
      try {
        const controls = document.querySelector('.bay-controls');
        const toolbarButtons = () => [...controls.children];
        const activityButtons = () => [...document.querySelectorAll('.bay-footer:not(.bay-zoom) > button')];
        const alertButtons = () => [...document.querySelectorAll('.bay-alerts-slot > button')];
        const label = (button) => button ? [button.getAttribute('aria-label'), button.textContent] : null;
        const empty = { ...sample, trouble: [] };
        const later = { ...sample, at: new Date(Date.parse(sample.at) + 1_000).toISOString() };
        const oneAlert = { ...later, trouble: sample.trouble.filter(({ kind }) => kind === 'approval') };

        function acrossRenders(readButtons, next, key) {
          const before = readButtons();
          const focused = before[0];
          focused?.focus();
          const state = () => {
            const after = readButtons();
            return { same: before.length > 0 && before.length === after.length && before.every((node, i) => node === after[i]),
              focused: document.activeElement === focused };
          };
          panel.setSnapshot(next);
          const snapshot = state();
          panel.addEvents([{ key, kind: 'message', at: next.at, subject: 'Harbor update' }]);
          return { snapshot, events: state() };
        }

        panel.setSnapshot(empty);
        const find = toolbarButtons()[0];
        const count = toolbarButtons().length;
        const alertLabels = [label(alertButtons()[0])];
        const toolbar = acrossRenders(toolbarButtons, sample, 'toolbar-update');
        alertLabels.push(label(alertButtons()[0]));
        const activity = acrossRenders(activityButtons, later, 'activity-update');
        panel.setOverflow(2);
        const activityLabel = label(activityButtons()[0]);
        const alerts = acrossRenders(alertButtons, oneAlert, 'alerts-update');
        alertLabels.push(label(alertButtons()[0]));
        alertButtons()[0]?.focus();
        panel.setSnapshot(empty);
        alertLabels.push(label(alertButtons()[0]));
        return { count, toolbar, activity, alerts, activityLabel, alertLabels, focusAfterClear: document.activeElement === find };
      } finally {
        panel.dispose();
      }
    }, snapshot);
    const retained = { snapshot: { same: true, focused: true }, events: { same: true, focused: true } };
    assert.deepEqual(trace, {
      count: 3, toolbar: retained, activity: retained, alerts: retained,
      activityLabel: ['Activity, 2 without couriers', 'Activity +2'],
      alertLabels: [null, ['Approvals and alerts (2)', 'Approvals and alerts (2)'],
        ['Approvals and alerts (1)', 'Approvals and alerts (1)'], null],
      focusAfterClear: true,
    }, 'Coast control identity, focus, and labels\n' + JSON.stringify(trace, null, 2));
  } finally {
    await page.close();
  }
}

async function picture(page, filename) {
  await page.screenshot({ path: join(output, filename + '.png') });
}

async function trackDraws(page) {
  await page.addInitScript(() => {
    window.coastDraws = 0;
    const prototype = WebGL2RenderingContext.prototype;
    const draw = prototype.drawElements;
    prototype.drawElements = function (...args) {
      window.coastDraws += 1;
      return draw.apply(this, args);
    };
  });
}

async function resizeAndPaint(page, width, height) {
  const viewport = page.viewportSize();
  if (viewport.width === width && viewport.height === height) return;
  const frames = await page.evaluate(() => window.coastDraws);
  await page.setViewportSize({ width, height });
  await page.waitForFunction((before) => window.coastDraws > before, frames);
}

async function checkMotionLayout(page) {
  const strip = page.getByRole('group', { name: 'Latest activity' });
  await strip.getByRole('button').nth(2).waitFor();
  for (const [width, height] of [[1440, 900], [1280, 720], [1024, 768]]) {
    await resizeAndPaint(page, width, height);
    await strip.waitFor();
    assert.equal(await strip.getByRole('button').count(), 3);
    assert.equal(await strip.locator('.bay-event-route').evaluateAll((nodes) =>
      nodes.every((node) => node.scrollWidth <= node.clientWidth + 1)), true);
    const boxes = await page.evaluate(() => {
      const bounds = document.querySelector('.bay-event-strip').getBoundingClientRect();
      const labels = [...document.querySelectorAll('.bay-label.bay-team, .bay-label.bay-alert')]
        .filter((element) => element.getClientRects().length && getComputedStyle(element).visibility === 'visible');
      return {
        visible: labels.length,
        collisions: labels.filter((label) => {
          const rect = label.getBoundingClientRect();
          return bounds.left < rect.right && bounds.right > rect.left &&
            bounds.top < rect.bottom && bounds.bottom > rect.top;
        }).length,
      };
    });
    assert.ok(boxes.visible > 0, 'Island labels remain visible');
    assert.equal(boxes.collisions, 0, 'No visible island label overlaps the event strip');
    await picture(page, 'coast-motion-' + width + 'x' + height);
  }
  await resizeAndPaint(page, 880, 720);
  await strip.waitFor({ state: 'hidden' });
  await page.getByRole('button', { name: 'Activity', exact: true }).waitFor();
  await resizeAndPaint(page, 1440, 900);
}

function monitor(page, errors) {
  page.on('pageerror', (error) => {
    errors.push(error.message);
    console.error('Map page error:', error.message);
  });
}

async function openAgent(page, query, role, { click = false } = {}) {
  // Enter keeps repeated navigation reliable during headless map redraws. The header check also uses real clicks.
  const activate = (button) => click ? button.click() : button.press('Enter');
  await activate(page.getByRole('button', { name: 'Find teams and agents' }));
  const directory = page.getByRole('region', { name: 'Directory' });
  await directory.getByRole('searchbox').fill(query);
  await activate(directory.getByRole('button', { name: new RegExp('^' + role + ' ') }));
  const agent = page.getByRole('region', { name: role, exact: true });
  await agent.waitFor();
  return agent;
}

async function checkAgentHeader(browser, width) {
  const page = await browser.newPage({ viewport: { width, height: width === 390 ? 844 : 900 }, reducedMotion: 'reduce' });
  page.setDefaultTimeout(15000);
  const errors = [];
  monitor(page, errors);
  const sample = structuredClone(snapshot);
  sample.projects[0].teams[0].lead_role = 'keeper';
  const who = sample.projects[0].teams[0].agents;
  const active = 'Verify the channel marks and document each discrepancy before the next crossing. ' +
    'Keep the upstream notes and <img src="/fixture-html"> together for the handover. ' +
    'Report the locations with the new reference coordinates and confirm that the north marker is still visible.';
  const task = { id: 't27', status: 'in_progress', title: active.slice(0, 200), title_truncated: true, since: fiveDaysAgo };
  const worker = who.find(({ role }) => role === 'reader');
  worker.tasks = [
    { id: 't26', status: 'blocked', title: 'Wait for the old chart', since: now },
    task, { id: 't28', status: 'open', title: 'Write a harbor note', since: now },
  ];
  worker.created_at = fiveDaysAgo;
  worker.about = 'Reviews café tests | checks backslashes \\ and "quotes".';
  worker.approval = { since: now };
  sample.trouble.push({ kind: 'human_ask', team: first.id, asker: 'Chart House.reader',
    subject: 'Which channel opens first?', since: now });
  const stopped = who.find(({ role }) => role === 'rigger');
  stopped.tasks = [{ id: 't45', status: 'blocked', title: 'Wait for the tide', since: now }];
  const lead = who.find(({ kind }) => kind === 'lead');
  lead.tasks = [{ id: 't41', status: 'review', title: 'Review the new mooring plan', since: now }];
  const orphaned = sample.projects[1].teams[0];
  const empty = orphaned.agents.find(({ role }) => role === 'surveyor');
  empty.tasks = [];
  empty.state = null;
  empty.model = null;
  empty.created_at = 'date not known';
  const answers = new Map(workAnswers);
  answers.set(worker.id, { ...answers.get(worker.id), open: {
    ...answers.get(worker.id).open, current_task_title: { id: task.id, title: active },
  } });
  const api = await mockApi(page, sample, { live: true, answers });
  try {
    await open(page);
    const drawer = await openAgent(page, 'shoal reader', 'reader', { click: true });
    const summary = drawer.locator('.bay-agent-summary');
    await summary.waitFor({ timeout: 5000 });
    const taskLink = summary.getByRole('link', { name: task.title, exact: true });
    await taskLink.waitFor();
    for (const value of ['t27', '+2 more', 'Doing now', 'Editing <coastal-note> & flags']) {
      await summary.getByText(value, { exact: true }).waitFor();
    }
    assert.equal(await summary.locator('img, coastal-note').count(), 0);
    assert.equal(await drawer.getByText('Doing now', { exact: true }).count(), 1);
    assert.ok(await taskLink.evaluate((link) =>
      link.getBoundingClientRect().height <= 2 * parseFloat(getComputedStyle(link).lineHeight) + 1), 'title uses at most two lines');

    async function checkPosition(drawer) {
      const complete = await drawer.evaluate((node) => {
        const header = node.querySelector('.bay-agent-summary').getBoundingClientRect();
        const pane = node.querySelector('.bay-agent-pane').getBoundingClientRect();
        const scroll = node.querySelector('.bay-scroll');
        return header.top >= 0 && header.bottom <= window.innerHeight &&
          header.bottom <= pane.top && scroll.scrollTop === 0;
      });
      assert.ok(complete, 'the summary is wholly visible above the pane without scrolling');
    }

    await drawer.getByText('Fixture agent screen', { exact: true }).waitFor();
    await checkPosition(drawer);
    await summary.getByText(/^Permission needed/).waitFor({ timeout: 5000 });
    await summary.getByRole('link', { name: 'Waiting for an answer' }).waitFor({ timeout: 5000 });
    await picture(page, `coast-agent-task-${width}`);
    const detailsToggle = summary.getByRole('button', { name: 'Agent details' });
    const facts = summary.locator('.bay-agent-summary-facts');
    if (width === 390) {
      assert.equal(await facts.isVisible(), false);
      assert.equal(await detailsToggle.getAttribute('aria-expanded'), 'false');
      await detailsToggle.click();
      assert.equal(await detailsToggle.getAttribute('aria-expanded'), 'true');
    } else assert.equal(await detailsToggle.isVisible(), false);
    for (const value of ['Claude Sonnet', 'Running', 'Team lead keeper']) {
      await facts.getByText(value, { exact: true }).waitFor();
    }
    await summary.getByText(worker.about, { exact: true }).waitFor();
    const created = facts.locator('time').filter({ hasText: /Agent created/ });
    assert.equal(await created.getAttribute('datetime'), fiveDaysAgo);
    if (width === 390) {
      await picture(page, `coast-agent-details-${width}`);
      await detailsToggle.press('Enter');
      assert.equal(await detailsToggle.getAttribute('aria-expanded'), 'false');
      assert.equal(await facts.isVisible(), false);
    }
    await taskLink.press('Enter');
    const fullTask = drawer.locator('.bay-scroll').getByText(active, { exact: true }).first();
    await fullTask.waitFor();
    assert.ok(await fullTask.evaluate((node) => node.closest('.bay-section')?.matches(':focus')),
      'the compact title leads to its full keyboard-accessible task record');
    assert.equal(await drawer.locator('img[src="/fixture-html"]').count(), 0);
    const mountedPane = await drawer.locator('.bay-agent-pane').elementHandle();
    const revisedTitle = 'Check the revised channel marks';
    worker.tasks[1] = { ...task, title: revisedTitle, title_truncated: false };
    api.update({ ...sample, at: new Date(Date.parse(now) + 1000).toISOString() });
    await refresh(page);
    await summary.getByRole('link', { name: revisedTitle, exact: true }).waitFor();
    await drawer.locator('.bay-scroll').getByText(revisedTitle, { exact: true }).waitFor();
    assert.equal(await drawer.getByText(active, { exact: true }).count(), 0, 'cached detail cannot replace a revised title');
    assert.ok(await mountedPane.evaluate((node) => node === document.querySelector('.bay-agent-pane')),
      'updating the summary keeps the existing agent pane mounted');

    const noTask = await openAgent(page, 'bay surveyor', 'surveyor');
    const emptySummary = noTask.locator('.bay-agent-summary');
    await emptySummary.getByText('No task on record', { exact: true }).waitFor();
    assert.equal(await emptySummary.getByText(/Team lead|Agent created|Claude Sonnet/).count(), 0);
    assert.equal(await emptySummary.locator('.bay-agent-summary-about').count(), 0);
    if (width === 390) {
      await emptySummary.locator('.bay-agent-summary-alerts').getByText('State not known yet', { exact: true }).waitFor();
    }
    await checkPosition(noTask);
    await picture(page, `coast-agent-no-task-${width}`);
    orphaned.counts.open = null;
    api.update({ ...sample, at: new Date(Date.parse(now) + 2000).toISOString() });
    await refresh(page);
    await emptySummary.getByText('Tasks not known', { exact: true }).waitFor();
    assert.equal(await emptySummary.getByText('No task on record', { exact: true }).count(), 0);

    const leadDrawer = await openAgent(page, 'shoal keeper', 'keeper');
    const leadSummary = leadDrawer.locator('.bay-agent-summary');
    await leadSummary.getByText('Review the new mooring plan', { exact: true }).waitFor();
    await leadSummary.getByText('Review', { exact: true }).waitFor({ timeout: 5000 });
    await checkPosition(leadDrawer);
    await picture(page, `coast-agent-lead-${width}`);
    if (width === 390) await leadSummary.getByRole('button', { name: 'Agent details' }).press('Enter');
    await leadSummary.getByText('Team lead', { exact: true }).waitFor();
    assert.equal(await leadSummary.getByText(/Team lead .+/).count(), 0);
    const stoppedDrawer = await openAgent(page, 'shoal rigger', 'rigger');
    const stoppedSummary = stoppedDrawer.locator('.bay-agent-summary');
    await stoppedSummary.getByText('Wait for the tide', { exact: true }).waitFor();
    await stoppedSummary.getByText('Blocked', { exact: true }).waitFor({ timeout: 5000 });
    const stoppedStatus = stoppedSummary.locator(width === 390 ? '.bay-agent-summary-alerts' : '.bay-agent-summary-facts');
    await stoppedStatus.getByText('Stopped', { exact: true }).waitFor({ timeout: 5000 });
    assert.ok(api.requests.some(({ id }) => id === reader.id));
    assert.deepEqual(errors, []);
    console.log(`Coast agent summaries passed at ${width}px.`);
  } finally {
    await page.close();
  }
}

async function checkShortAgentDetails(browser) {
  const page = await browser.newPage({ viewport: { width: 667, height: 375 }, reducedMotion: 'reduce' });
  page.setDefaultTimeout(10000);
  const sample = structuredClone(snapshot);
  const fixtureTeam = sample.projects[0].teams[0];
  fixtureTeam.lead_role = 'keeper';
  const worker = fixtureTeam.agents.find(({ role }) => role === 'reader');
  worker.about = 'Reviews the coast charts and records discrepancies between the northern and southern channels before the tide turns.';
  worker.created_at = fiveDaysAgo;
  worker.approval = { since: now };
  const step = 'Checking both channels against the latest tide tables and marking discrepancies that affect the next crossing.';
  const answers = new Map(workAnswers);
  answers.set(worker.id, { ...answers.get(worker.id), doing: { kind: 'reading', text: step, at: now } });
  const api = await mockApi(page, sample, { live: true, answers });
  try {
    await open(page);
    const drawer = await openAgent(page, 'shoal reader', 'reader');
    const summary = drawer.locator('.bay-agent-summary');
    const toggle = summary.getByRole('button', { name: 'Agent details' });
    await summary.getByText(/^Permission needed/).waitFor();
    const stepText = summary.getByText(step, { exact: true });
    await stepText.waitFor();
    assert.equal(await toggle.getAttribute('aria-expanded'), 'false');
    await toggle.click();
    assert.equal(await toggle.getAttribute('aria-expanded'), 'true');
    const details = summary.getByRole('region', { name: 'Agent details' });
    await details.getByText(worker.about, { exact: true }).waitFor();
    await details.getByText('Claude Sonnet', { exact: true }).waitFor();
    await details.getByText('Team lead keeper', { exact: true }).waitFor();
    assert.equal(await details.locator('time').getAttribute('datetime'), fiveDaysAgo);
    assert.ok(await stepText.evaluate((node) => {
      const line = parseFloat(getComputedStyle(node).lineHeight);
      return node.getBoundingClientRect().height >= 1.9 * line;
    }), 'the expanded current step has two visible lines');
    const scrolled = await details.evaluate((node) => {
      node.scrollTop = node.scrollHeight;
      return node.scrollTop;
    });
    assert.ok(scrolled > 0, 'the facts have their own scroll in the short drawer');
    await details.focus();
    assert.ok(await details.evaluate((node) => document.activeElement === node));
    const updated = worker.about.replace('Reviews', 'Updates');
    worker.about = updated;
    api.update({ ...sample, at: new Date(Date.parse(now) + 1000).toISOString() });
    await refresh(page);
    await details.getByText(updated, { exact: true }).waitFor();
    assert.equal(await toggle.getAttribute('aria-expanded'), 'true');
    assert.equal(await details.evaluate((node) => node.scrollTop), scrolled);
    assert.ok(await details.evaluate((node) => document.activeElement === node),
      'the keyboard keeps focus on the details scroller after a snapshot redraw');
    assert.ok(await details.evaluate((node) =>
      node.getBoundingClientRect().bottom <= node.closest('.bay-drawer').getBoundingClientRect().bottom),
    'the bottom of the details stays inside the drawer');
    await picture(page, 'coast-agent-details-667x375');
    await summary.getByRole('link', { name: step, exact: true }).press('Enter');
    const fullStep = drawer.locator('.bay-current-step-record');
    await fullStep.getByText(step, { exact: true }).waitFor();
    assert.ok(await fullStep.evaluate((node) => document.activeElement === node &&
      node.querySelector('.bay-task').scrollHeight === node.querySelector('.bay-task').clientHeight),
    'the keyboard opens the complete current step in the scrolling record');
  } finally {
    await page.close();
  }
}

async function checkLateAnswer(page) {
  const trace = await page.evaluate(async ({ sample, firstId, secondId }) => {
    const { createPanel } = await import('/assets/themes/coast/panel.js');
    const host = document.createElement('div');
    const inFlight = new Map();
    const panel = createPanel(host, {
      requestSend: async () => ({}),
      requestAgent(id, signal) {
        return new Promise((resolve) => { inFlight.set(id, { resolve, signal }); });
      },
    });
    panel.setSnapshot(sample);
    panel.select(firstId);
    panel.select(secondId);
    const older = inFlight.get(firstId);
    const newer = inFlight.get(secondId);
    newer.resolve({
      agent: secondId, at: sample.at,
      doing: { kind: 'reading', text: 'Current agent answer', at: sample.at },
    });
    await Promise.resolve();
    older.resolve({
      agent: firstId, at: sample.at,
      doing: { kind: 'reading', text: 'Late other agent answer', at: sample.at },
    });
    await Promise.resolve();
    const pane = host.querySelector('.bay-agent-pane');
    const sendBox = host.querySelector('.bay-scroll > .bay-send');
    const record = host.querySelector('.bay-scroll > .bay-section:not(.bay-send)');
    const result = {
      aborted: older.signal.aborted,
      current: host.textContent.includes('Current agent answer'),
      late: host.textContent.includes('Late other agent answer'),
      messageHeading: sendBox?.querySelector(':scope > .bay-kicker')?.textContent,
      messageBetweenPaneAndRecord: Boolean(pane && sendBox && record &&
        pane.compareDocumentPosition(sendBox) & Node.DOCUMENT_POSITION_FOLLOWING &&
        sendBox.compareDocumentPosition(record) & Node.DOCUMENT_POSITION_FOLLOWING),
    };
    panel.dispose();
    return result;
  }, { sample: snapshot, firstId: reader.id, secondId: keeper.id });
  assert.deepEqual(trace, { aborted: true, current: true, late: false,
    messageHeading: 'Message', messageBetweenPaneAndRecord: true });
}

async function checkAgentWork(page, api) {
  await page.getByRole('button', { name: 'Whole machine' }).first().click();
  const cold = api.hold(reader.id);
  const warm = api.hold(reader.id);
  const worker = await openAgent(page, 'shoal reader', 'reader');
  const work = worker.locator('.bay-work-now');
  const markupLike = 'Editing <coastal-note> & flags';
  const loading = worker.getByText('Reading work details…', { exact: true });
  await loading.waitFor();
  const retry = page.waitForRequest((request) => {
    const url = new URL(request.url());
    return url.pathname === '/api/agent' && url.searchParams.get('agent') === reader.id;
  });
  cold(503);
  await retry;
  assert.equal(await loading.count(), 1);
  assert.equal(await worker.getByText('Work details unavailable', { exact: true }).count(), 0);
  assert.equal(await worker.getByText('No earlier steps known', { exact: true }).count(), 0);
  assert.equal(await worker.getByText('Produced on this task', { exact: true }).count(), 0);
  warm(200);
  await work.getByText(markupLike, { exact: true }).waitFor();
  assert.equal(await loading.count(), 0);
  assert.equal(await worker.locator('.bay-agent-summary-activity-details .bay-state').textContent(), 'Working: wrote just now');
  assert.equal(await worker.locator('coastal-note').count(), 0);
  await worker.getByText('3 files touched', { exact: true }).waitFor();
  await worker.getByText('Where is the mark?', { exact: true }).waitFor();
  await worker.getByText('Charts & bearings', { exact: true }).waitFor();
  assert.doesNotMatch(await worker.innerText(), /(?:shoal|bay)/i);
  const headings = await worker.locator('.bay-scroll > .bay-section > .bay-kicker').allTextContents();
  assert.deepEqual(headings.slice(0, 5), [
    'Last 5 steps', 'Produced on this task', 'Last message sent',
    'Last message received', 'In progress · t1',
  ]);
  const metrics = worker.locator('.bay-agent-metrics');
  assert.equal(await metrics.evaluate((element) => element.open), false);
  const castNotice = page.locator('.bay-cast-notice');
  for (const [width, height] of [[1440, 900], [1024, 768], [390, 844]]) {
    await resizeAndPaint(page, width, height);
    if (await castNotice.isVisible()) {
      const coversMapLabel = await castNotice.evaluate((notice) => {
        const box = notice.getBoundingClientRect();
        return [...document.querySelectorAll('.bay-label, .bay-event-strip')].some((element) => {
          if (!element.getClientRects().length || getComputedStyle(element).visibility !== 'visible') return false;
          const rect = element.getBoundingClientRect();
          return box.left < rect.right && box.right > rect.left && box.top < rect.bottom && box.bottom > rect.top;
        });
      });
      assert.equal(coversMapLabel, false);
    }
    await picture(page, 'coast-work-' + width + 'x' + height);
  }
  await resizeAndPaint(page, 1440, 900);
  await metrics.locator('summary').press('Enter');
  assert.equal(await metrics.evaluate((element) => element.open), true);

  api.fail(reader.id, 404);
  const stale = worker.getByText(/Work details unavailable · last updated/);
  await stale.waitFor();
  await work.getByText(markupLike, { exact: true }).waitFor();
  assert.equal(await metrics.evaluate((element) => element.open), true);
  const beforeHidden = api.requests.length;
  await page.evaluate(() => {
    Object.defineProperty(document, 'hidden', { value: true, configurable: true });
    document.dispatchEvent(new Event('visibilitychange'));
  });
  await page.waitForTimeout(3200);
  assert.equal(api.requests.length, beforeHidden);
  api.fail(reader.id, 200);
  await page.evaluate(() => {
    delete document.hidden;
    document.dispatchEvent(new Event('visibilitychange'));
  });
  await stale.waitFor({ state: 'hidden' });

  const lead = await openAgent(page, 'shoal keeper', 'keeper');
  const doing = lead.locator('.bay-work-now');
  await doing.getByText('Finished its turn', { exact: true }).waitFor();
  assert.equal(await lead.locator('.bay-agent-summary-activity-details .bay-state').textContent(), 'Last wrote just now');
  await lead.locator('.bay-agent-summary').getByText('No task on record', { exact: true }).waitFor();
  await lead.getByText('Check the buoy', { exact: true }).waitFor();
  await lead.getByText('Briefing is ready', { exact: true }).waitFor();
  await lead.getByText('Ran 3 commands', { exact: true }).waitFor();
  await lead.getByText('Running a command', { exact: true }).waitFor();
  await lead.getByText('Open briefing question', { exact: true }).waitFor();
  await lead.getByText('Confirm the mooring', { exact: true }).waitFor();
  await lead.getByText('Check the channel marker', { exact: true }).waitFor();
  const empty = await openAgent(page, 'bay surveyor', 'surveyor');
  await empty.getByText('No step known', { exact: true }).waitFor();
  await empty.getByText('No earlier steps known', { exact: true }).waitFor();
  await empty.getByText('Files touched not known', { exact: true }).waitFor();
  assert.equal(await empty.getByText('No message known', { exact: true }).count(), 2);
  await page.getByRole('button', { name: 'Whole machine' }).first().click();
  const beforeClose = api.requests.length;
  await page.waitForTimeout(3200);
  assert.equal(api.requests.length, beforeClose);
  assert.ok(api.requests.some(({ id }) => id === reader.id));
  assert.ok(api.requests.every(({ method, key }) => method === 'GET' && key === 'generated-fixture'));
  await checkLateAnswer(page);
}

async function checkViews(page, api) {
  let releaseAsks;
  const firstAsks = new Promise((resolve) => { releaseAsks = resolve; });
  await page.route(origin + '/api/asks', async (route) => {
    await firstAsks;
    await route.fallback();
  }, { times: 1 });
  await open(page);
  try {
    await page.getByRole('button', { name: 'What needs me not known yet', exact: true }).waitFor();
  } finally {
    releaseAsks();
  }
  await page.getByText(/Loading the current state/).waitFor();
  await page.getByRole('button', { name: 'What needs me 0', exact: true }).waitFor();
  await page.getByRole('button', { name: 'Messages for you not known' }).waitFor();
  const strip = page.getByRole('group', { name: 'Latest activity' });
  const titles = strip.locator('.bay-event-title');
  await strip.getByText('Note 6', { exact: true }).waitFor();
  assert.deepEqual(await titles.allTextContents(), ['Note 6', 'Note 5', 'Note 4']);
  assert.equal(await strip.locator('.bay-event-route').first().textContent(), 'Chart House keeper gave reader a task');
  assert.equal(await strip.locator('.bay-event-route').nth(1).textContent(), 'Chart House keeper → reader');
  assert.equal((await strip.locator('.bay-event-what').nth(1).textContent()).trim(), '·');
  assert.match(await strip.locator('.bay-event-time').first().textContent(), /^\d{2}:\d{2}$/);
  assert.equal(await strip.locator('.bay-event-new').count(), 0);
  if (motionLayout && !capture) await checkMotionLayout(page);
  await page.getByRole('button', { name: 'Find teams and agents' }).press('Enter');
  const search = page.getByRole('searchbox');
  const drawer = page.getByRole('region', { name: 'Directory' });
  const namesakes = drawer.getByRole('button', { name: /^Chart House/ });
  assert.equal(await namesakes.count(), 2);
  assert.equal(await drawer.getByText('Parked', { exact: true }).count(), 0);
  await search.fill('shoal chart house');
  assert.equal(await namesakes.count(), 1);
  await drawer.getByRole('button', { name: /keeper.*State not known yet/ }).waitFor();
  await picture(page, 'coast-provisional-1440');

  api.update(snapshot);
  await refresh(page);
  await page.getByText(/2 active teams · 3 running · 2 stopped/).waitFor();
  assert.equal(await search.inputValue(), 'shoal chart house');
  assert.ok(await search.evaluate((element) => element === document.activeElement));
  await namesakes.press('Enter');
  const teamDetail = page.getByRole('region', { name: 'Chart House' });
  await teamDetail.getByText('Current focus', { exact: true }).waitFor();
  await teamDetail.getByRole('button', { name: /stopped agent/ }).click();
  await teamDetail.getByRole('button', { name: /^rigger / }).waitFor();
  await teamDetail.getByRole('button', { name: /^rigger / }).click();
  const agentDetail = page.getByRole('region', { name: 'rigger' });
  await agentDetail.getByText('Work details unavailable', { exact: true }).waitFor();
  await agentDetail.getByText('No step known', { exact: true }).waitFor();
  assert.equal(await agentDetail.getByText('No earlier steps known', { exact: true }).count(), 0);
  assert.equal(await agentDetail.getByText('Reading work details…', { exact: true }).count(), 0);
  await agentDetail.locator('.bay-agent-metrics summary').click();
  await agentDetail.getByText('coast/marks', { exact: true }).waitFor();
  assert.equal(await agentDetail.getByRole('meter').getAttribute('aria-valuenow'), '48');
  const noClass = agentDetail.locator('.bay-section').filter({
    has: page.getByText('Recheck the channel markers', { exact: true }),
  });
  const noId = agentDetail.locator('.bay-section').filter({
    has: page.getByText('Read the channel chart', { exact: true }),
  });
  assert.equal(await noClass.locator('.bay-sub').textContent(), '5 d ago');
  assert.equal(await noId.locator('.bay-kicker').textContent(), 'Blocked');
  assert.doesNotMatch(await page.locator('.bay-ui').innerText(), /\bundefined\b/i);

  const urgency = page.getByRole('button', { name: 'Approvals and alerts (2)', exact: true });
  await page.getByRole('button', { name: '3 messages for you' }).waitFor();
  await urgency.press('Enter');
  const work = page.getByRole('region', { name: 'Approvals and alerts' });
  await work.getByText('Keeper requests permission', { exact: true }).waitFor();
  assert.equal(await work.getByRole('button', { name: 'Permission requested' }).count(), 0);

  await page.getByRole('button', { name: 'Whole machine' }).first().click();
  await strip.waitFor();
  await strip.evaluate((node) => {
    const observer = new MutationObserver(() => {
      if ([...node.querySelectorAll('.bay-event-new')].some((entry) => entry.textContent.includes('Channel marks <draft>'))) {
        node.dataset.highlightSeen = 'true';
        observer.disconnect();
      }
    });
    observer.observe(node, { childList: true, subtree: true });
  });
  api.event(seededEvents.at(-1));
  api.event({
    key: 'm1', kind: 'message', at: now, from: keeper.id, to: 'human',
    subject: 'Re: Channel marks <draft>', title: 'Channel marks <draft>', what: 'answer', task: 't12',
  });
  const newEvent = strip.getByRole('button').filter({ hasText: 'Channel marks <draft>' });
  await newEvent.waitFor();
  assert.equal(await strip.getAttribute('data-highlight-seen'), 'true');
  assert.equal(await newEvent.evaluate((node) => node.classList.contains('bay-event-new')), true);
  assert.equal(await strip.getByText('Note 6', { exact: true }).count(), 1);
  await newEvent.click();
  const details = page.getByRole('region', { name: 'Event details' });
  await details.getByText('Channel marks <draft>', { exact: true }).waitFor();
  await details.getByText('your CTO', { exact: true }).waitFor();
  await details.getByText('you', { exact: true }).waitFor();
  await details.getByText('answer', { exact: true }).waitFor();
  await details.getByText('t12', { exact: true }).waitFor();
  await picture(page, 'coast-motion-event');
  await details.getByRole('button', { name: 'Close' }).click();
  await page.getByRole('button', { name: 'Activity', exact: true }).click();
  const log = page.getByRole('group', { name: 'Event log' });
  await log.waitFor();
  assert.equal(await log.getByRole('button').count(), 8);
  assert.equal(await log.getByText('Note 6', { exact: true }).count(), 1);
  assert.equal(await log.locator('.bay-event-title').first().textContent(), 'Channel marks <draft>');
  const location = await page.evaluate(async (sample) => {
    const { createPanel } = await import('/assets/themes/coast/panel.js');
    const host = document.createElement('div');
    const events = [];
    const panel = createPanel(host, { onLocateEvent: (event) => events.push(event.key) });
    panel.setSnapshot(sample);
    host.querySelector('.bay-event-line').click();
    panel.inspectEvent(sample.recent_events[0]);
    panel.setZoom('agent');
    const agentStrip = host.querySelector('.bay-event-strip') !== null;
    panel.setZoom('machine');
    const machineStrip = host.querySelector('.bay-event-strip') !== null;
    panel.dispose();
    return { events, agentStrip, machineStrip };
  }, snapshot);
  assert.deepEqual(location, { events: ['history-6'], agentStrip: false, machineStrip: true });
  const overflow = await page.evaluate(async () => {
    const { createPanel } = await import('/assets/themes/coast/panel.js');
    const host = document.createElement('div');
    const panel = createPanel(host);
    panel.setOverflow(12);
    const label = host.querySelector('.bay-footer button').getAttribute('aria-label');
    panel.dispose();
    return label;
  });
  assert.equal(overflow, 'Activity, 12 without couriers');
  await picture(page, 'coast-motion-log');
  assert.equal(await page.locator('.wm-ui').count(), 0);
  await checkAgentWork(page, api);
}

async function captureReal(page) {
  if (!capture) return;
  const saved = JSON.parse(await readFile(capture, 'utf8'));
  const running = saved.projects.flatMap(({ teams }) => teams).find((entry) =>
    entry.state === 'running' && entry.agents.some((agent) => agent.state === 'running'));
  assert.ok(running, 'The captured sample has at least one active team');
  await mockApi(page, saved);
  await open(page);
  await page.getByText(/active teams? · .* running/).waitFor();
  if (motionLayout) {
    assert.ok(saved.recent_events?.length >= 3, 'The motion capture includes recent feed events');
    await page.getByRole('button', { name: 'Activity', exact: true }).click();
    const log = page.getByRole('group', { name: 'Event log' });
    await log.waitFor();
    assert.equal(await log.getByRole('button').count(), new Set(saved.recent_events.map(({ key }) => key)).size);
    const routes = await log.locator('.bay-event-route').allTextContents();
    assert.doesNotMatch(routes.join(' '), /\b(?:Unknown|undefined)\b|\//i);
    if (saved.recent_events.some(({ from }) => from === 'wolfmux')) assert.ok(routes.some((route) => route.includes('Wolfmux')));
    if (saved.recent_events.some(({ from, to }) => !from && to)) assert.ok(routes.some((route) => route.startsWith('to ')));
    await page.getByRole('region', { name: 'Activity' }).getByRole('button', { name: 'Close' }).click();
    await checkMotionLayout(page);
    return;
  }
  await page.getByRole('button', { name: 'Find teams and agents' }).click();
  const directory = page.getByRole('region', { name: 'Directory' });
  await directory.getByRole('searchbox').fill(running.name);
  await directory.getByRole('button').filter({ has: page.getByText(running.name, { exact: true }) }).first().click();
  await page.getByRole('region', { name: running.name, exact: true }).waitFor();
  for (const width of [1440, 1024]) {
    await resizeAndPaint(page, width, 850);
    await picture(page, 'coast-captured-' + width);
  }
}

async function checkRules(page) {
  await mockApi(page, snapshot);
  const rules = { sections: [
    { id: 'protocol', title: 'Wolfmux protocol', items: [{
      id: 'manager', title: 'One manager', summary: 'The lead assigns and reviews work.',
      body: 'Workers report to their own lead.', source: 'TEAM_PROTOCOL.md',
    }, {
      id: 'mail', title: 'Check your mail', summary: 'Your tasks and messages arrive in Wolfmux mail.',
      body: 'Run teamctl mail to read your open tasks and messages.', source: 'TEAM_PROTOCOL.md',
    }] },
    { id: 'memories', title: 'Team rules and shared memories', items: [{
      id: 'fixture', title: 'harbor · fixture-check', body: 'Use the isolated fixture. The marker is <b>ready</b>.',
      source: 'Shared memory: harbor', changed_by: 'default.lead', changed_at: '2026-12-29T08:30:00Z',
    }] },
  ] };
  const requests = [];
  let status = 503;
  await page.route(origin + '/api/rules', (route) => {
    const request = route.request();
    requests.push({ method: request.method(), key: request.headers()['x-wolfmux-map-key'] });
    return status === 200 ? route.fulfill({ json: rules }) : route.fulfill({ status });
  });

  await open(page);
  const trigger = page.getByRole('button', { name: 'Rules', exact: true });
  const dialog = page.getByRole('dialog', { name: 'Rules' });
  const search = dialog.getByRole('searchbox');
  assert.equal(await page.locator('.bay-header').getByRole('button', { name: 'Rules', exact: true }).count(), 1);
  assert.equal(requests.length, 0);
  await trigger.click();
  await dialog.getByText('Could not load rules.').waitFor();
  status = 200;
  await dialog.getByRole('button', { name: 'Try again' }).click();
  await dialog.getByRole('heading', { name: 'One manager' }).waitFor();
  assert.deepEqual(requests, [
    { method: 'GET', key: 'generated-fixture' }, { method: 'GET', key: 'generated-fixture' },
  ]);

  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: width === 390 ? 844 : 900 });
    await page.mouse.move(width - 1, 1);
    const box = await dialog.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width);
    assert.ok(await dialog.evaluate((element) => element.scrollWidth === element.clientWidth));
    await picture(page, 'rules-' + width);
  }

  await search.press('ArrowDown');
  await dialog.getByRole('button', { name: 'One manager' }).press('ArrowDown');
  assert.equal(await page.locator(':focus').textContent(), 'Check your mail');
  await page.keyboard.press('Enter');
  await dialog.getByRole('heading', { name: 'Check your mail' }).waitFor();
  await search.fill('ready');
  await dialog.getByRole('heading', { name: 'harbor · fixture-check' }).waitFor();
  assert.equal(await dialog.getByRole('article').count(), 1);
  assert.equal(await dialog.locator('b').count(), 0);
  await dialog.getByText('Use the isolated fixture. The marker is <b>ready</b>.').waitFor();
  await dialog.getByRole('button', { name: 'Close' }).click();

  await page.getByRole('button', { name: 'Find teams and agents' }).click();
  const drawer = page.getByRole('region', { name: 'Directory' });
  await drawer.waitFor();
  await trigger.click();
  await search.fill('lead');
  await dialog.getByRole('heading', { name: 'One manager' }).waitFor();
  await page.evaluate(() => {
    document.querySelector('.bay-ui').addEventListener('keydown', (event) => {
      if (event.key === 'Escape') document.body.dataset.rulesEscapeLeaked = 'yes';
    });
  });
  await page.keyboard.press('Escape');
  await dialog.waitFor({ state: 'hidden' });
  assert.equal(await page.locator('body').getAttribute('data-rules-escape-leaked'), null);
  assert.equal(await trigger.evaluate((button) => button === document.activeElement), true);
  assert.equal(await drawer.isVisible(), true);

  status = 403;
  await trigger.click();
  await dialog.getByText('This page has no valid key. Run teamctl map again.').waitFor();
  assert.equal(await dialog.getByRole('button', { name: 'Try again' }).count(), 0);
}

async function checkUnblock(page, width) {
  const api = await mockApi(page, unblockSnapshot, { live: true });
  const posts = () => api.commandRequests.filter(({ method }) => method === 'POST');
  const confirmCommand = "env 'WOLFMUX_HOME=/tmp/Map Trial/home' 'WOLFMUX_DATA=/tmp/Map Trial/data' "
    + "'/tmp/Map Trial/bin/teamctl' map confirm";
  let receipt;
  api.onCommand((body) => {
    if (body.kind === 'discard') {
      const list = { ...receipt, state: 'discarded' };
      api.commands({ waiting: null, recent: [list] });
      return { json: { list } };
    }
    if (posts().length === 1) {
      return { status: 409, json: { error: { code: 'state', text: 'Ignored response text',
        items: [{ n: 1, code: 'blocked_again', text: 'Ignored response text' }] } } };
    }
    receipt = {
      id: body.id, kind: 'unblock', check: '4821', state: 'waiting', created: now,
      expires: new Date(Date.parse(now) + 600000).toISOString(),
      items: body.items.map((item, n) => ({
        ...blockedCases[n], ...item, n, role: item.agent.split('/').at(-1),
        state: 'waiting', code: null, text: '', at: null,
      })),
    };
    api.commands({ waiting: receipt, recent: [], confirm_command: confirmCommand });
    return { json: { list: receipt, confirm_command: confirmCommand } };
  });

  await open(page);
  const readerPanel = await openAgent(page, 'shoal reader', 'reader');
  if (width === 390) {
    const pingNote = readerPanel.locator('.bay-send-ping-note');
    await pingNote.waitFor();
    assert.ok(await pingNote.evaluate((note) => {
      const range = document.createRange();
      range.selectNodeContents(note);
      const preview = range.getBoundingClientRect();
      const scroll = note.closest('.bay-scroll');
      const bounds = scroll.getBoundingClientRect();
      return scroll.scrollTop === 0 && preview.top >= bounds.top && preview.bottom <= bounds.bottom;
    }), 'the complete Sends text fits on the phone before scrolling');
    await picture(page, 'agent-phone-sends');
  }
  await readerPanel.getByText('Send a note', { exact: true }).click();
  const message = readerPanel.getByRole('textbox', { name: 'Message', exact: true });
  await message.fill('Keep this message draft.');
  assert.ok(await readerPanel.evaluate((drawer) => {
    const screen = drawer.querySelector('.bay-live-screen');
    const note = drawer.querySelector('.bay-chat-thread');
    const record = drawer.querySelector('.bay-current-task-record');
    return Boolean(screen && note && record &&
      screen.compareDocumentPosition(note) & Node.DOCUMENT_POSITION_FOLLOWING &&
      note.compareDocumentPosition(record) & Node.DOCUMENT_POSITION_FOLLOWING);
  }), 'the Message composer follows the screen and precedes the task record');
  await message.evaluate((field) => field.setSelectionRange(3, 8));
  const originalField = await message.elementHandle();
  const refreshedTitle = 'Review the channel chart at low tide';
  api.update({ ...unblockSnapshot, projects: unblockSnapshot.projects.map((project) => ({
    ...project, teams: project.teams.map((team) => ({
      ...team, agents: team.agents.map((agent) => agent.id !== reader.id ? agent : {
        ...agent, tasks: agent.tasks.map((task) => ({ ...task, title: refreshedTitle })),
      }),
    })),
  })) });
  await readerPanel.locator('.bay-agent-summary').getByText(refreshedTitle, { exact: true }).waitFor({ timeout: 25000 });
  assert.equal(await message.inputValue(), 'Keep this message draft.');
  assert.equal(await message.evaluate((field, original) => field === original &&
    field === document.activeElement && field.selectionStart === 3 && field.selectionEnd === 8, originalField), true);
  await page.getByRole('button', { name: 'Unblock', exact: true }).click();
  const panel = page.getByRole('dialog', { name: 'What needs me' });
  const first = panel.getByRole('checkbox', { name: /Review the channel chart/ });
  const second = panel.getByRole('checkbox', { name: /Check the west markers/ });
  const prepare = panel.getByRole('button', { name: 'Prepare', exact: true });
  await first.waitFor();
  assert.equal(await first.isChecked(), true);
  assert.equal(await prepare.isDisabled(), true);
  assert.equal(await panel.getByRole('checkbox').count(), 2);
  await panel.getByText('Nobody is assigned. The lead must assign it first.', { exact: true }).waitFor();
  await panel.getByRole('heading', { name: 'Which harbor should open first?', exact: true }).waitFor();
  assert.equal(await panel.getByText(/nobody is working on it/).count(), 0);
  await second.check();
  await panel.getByText(/nobody is working on it/).waitFor();
  const editor = panel.getByRole('textbox', { name: 'Reason for selected tasks' });
  await editor.fill('Use the December chart.');
  await editor.press('Enter');
  await editor.press('End');
  await editor.pressSequentially('Keep the notes.');
  assert.equal(posts().length, 0);
  await refresh(page);
  assert.equal(await editor.inputValue(), 'Use the December chart.\nKeep the notes.');
  await page.waitForFunction(() => document.activeElement?.tagName === 'TEXTAREA');

  await panel.evaluate((dialog) => {
    dialog.addEventListener('close', () => { dialog.dataset.coastClosed = ''; }, { once: true });
  });
  await panel.getByRole('button', { name: 'Close questions' }).press('Enter');
  await page.locator('.map-questions-dialog[data-coast-closed]').waitFor({ state: 'attached' });
  await openAgent(page, 'shoal reader', 'reader');
  await readerPanel.getByText('Send a note', { exact: true }).click();
  assert.equal(await message.inputValue(), 'Keep this message draft.');
  await openAgent(page, 'bay surveyor', 'surveyor');
  await page.getByRole('button', { name: /^What needs me / }).click();
  const fold = panel.getByRole('button', { name: 'Waiting on others (3)', exact: true });
  assert.equal(await fold.getAttribute('aria-expanded'), 'false');
  await fold.click();
  assert.equal(await second.isChecked(), true);
  assert.equal(await editor.inputValue(), 'Use the December chart.\nKeep the notes.');
  const secondCard = panel.locator('section.map-commands-task').filter({
    has: page.getByRole('checkbox', { name: /Check the west markers/ }),
  });
  await secondCard.getByRole('button', { name: 'Change reason for this task' }).click();
  await panel.getByRole('textbox', { name: 'Reason for t12', exact: true }).fill('Check the <field notes>.');
  await picture(page, 'unblock-draft-' + width);
  await prepare.click();
  await secondCard.getByText('This task was blocked again since you looked.', { exact: true }).waitFor();
  assert.equal(await panel.getByText('Ignored response text').count(), 0);
  assert.equal(await first.isChecked(), true);
  assert.equal(await second.isChecked(), true);
  await prepare.click();
  await panel.getByText('Check number 4821', { exact: true }).waitFor();
  assert.equal(posts().length, 2);
  assert.ok(api.commandRequests.every(({ key }) => key === 'generated-fixture'));
  const payload = posts()[0].body;
  assert.deepEqual(payload, posts()[1].body);
  assert.deepEqual(Object.keys(payload), ['id', 'kind', 'items']);
  assert.match(payload.id, /^[A-Za-z0-9_-]{22,64}$/);
  assert.deepEqual(payload.items, [
    { agent: reader.id, task: 't12', since: now, reason: 'Use the December chart.\nKeep the notes.' },
    { agent: surveyor.id, task: 't12', since: fiveDaysAgo, reason: 'Check the <field notes>.' },
  ]);
  assert.equal(await panel.getByText('Check the <field notes>.', { exact: true }).count(), 1);
  await panel.getByText(/Open a new Terminal window\. Paste the command and press Return/).waitFor();
  assert.equal(await panel.locator('code').textContent(), confirmCommand);
  const copy = panel.getByRole('button', { name: 'Copy command' });
  await copy.click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), confirmCommand);
  assert.equal(await panel.getByText(/^Unblocked\./).count(), 0);
  await picture(page, 'unblock-prepared-' + width);

  api.commands({ waiting: { ...receipt, state: 'taken' }, recent: [] });
  await panel.getByText('The terminal is handling this list.', { exact: true }).waitFor();
  assert.equal(await panel.getByRole('button', { name: 'Discard list' }).count(), 0);
  const result = {
    ...receipt, state: 'unknown',
    items: [
      { ...receipt.items[0], state: 'done', code: 0, text: 'Unblocked. 14:32, by you.', at: now },
      { ...receipt.items[1], state: 'unknown', code: 124, at: now },
    ],
  };
  api.commands({ waiting: null, recent: [result] });
  const results = panel.locator('ol li');
  await results.nth(0).getByText('Unblocked. 14:32, by you.', { exact: true }).waitFor();
  await results.nth(1).getByText('Not known whether this ran. The task is now: blocked.',
    { exact: true }).waitFor();
  assert.equal(await results.nth(1).getByText(/Unblocked/).count(), 0);
  await picture(page, 'unblock-results-' + width);
  await panel.getByRole('button', { name: 'Back to questions' }).click();

  await second.check();
  api.update({ ...unblockSnapshot, blocked: blockedCases.map((row) => row.agent === surveyor.id ?
    { ...row, since: now } : row) });
  await refresh(page);
  await panel.getByText('A task changed and its tick was removed. Check the list again.', { exact: true }).waitFor();
  assert.equal(await second.isChecked(), false);
  assert.equal(posts().length, 2);
  assert.doesNotMatch(page.url(), /December|field|reason/);
  assert.equal(await page.evaluate(() => JSON.stringify({ ...localStorage, ...sessionStorage }).includes('field notes')), false);

  receipt = { ...receipt, id: 'foreign-fixture', check: '3284' };
  api.commands({ waiting: receipt, recent: [result] });
  await panel.getByText('Another list is waiting. Confirm only if you ticked this list.').waitFor();
  assert.equal(await panel.locator('code').textContent(), 'teamctl map confirm');
  await copy.click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), 'teamctl map confirm');
  const nextCommand = 'env WOLFMUX_DATA=/tmp/new-map/data /tmp/new-map/teamctl map confirm';
  api.commands({ waiting: receipt, recent: [result], confirm_command: nextCommand });
  await panel.getByText(nextCommand, { exact: true }).waitFor();
  await copy.click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), nextCommand);
  await panel.getByRole('button', { name: 'Discard list' }).click();
  await panel.getByText('Results · Discarded', { exact: true }).waitFor();
  assert.deepEqual(posts()[2].body, { id: 'foreign-fixture', kind: 'discard' });
}

async function checkWaiting(browser, width, mode) {
  const page = await browser.newPage({ viewport: { width, height: width === 390 ? 844 : 900 }, reducedMotion: 'reduce' });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  page.setDefaultTimeout(10000);
  try {
    const reply = { kind: 'human_ask', id: 'm42', key: 'shoal/msg/42', subject: 'Which chart should we use?',
      agent: reader.id, team: first.id, asker: reader.id, task: blockedCases[0].task, since: now };
    const blockedTrouble = blockedCases.map((row) => ({ kind: 'blocked', agent: row.agent, team: row.team, text: row.title }));
    const onlyBlocked = { ...unblockSnapshot, trouble: blockedTrouble };
    if (mode === 'count') {
      const approval = snapshot.trouble.find(({ kind }) => kind === 'approval');
      await mockApi(page, { ...onlyBlocked, trouble: [...blockedTrouble, reply, approval] });
      for (const theme of ['archipelago', 'islands']) {
        await page.goto(origin + '/?theme=' + theme + '#key=generated-fixture');
        const button = page.getByRole('button', { name: 'What needs me 2', exact: true });
        await button.waitFor();
        await button.click();
        const modal = page.getByRole('dialog', { name: 'What needs me' });
        await modal.getByRole('region', { name: reply.subject }).waitFor();
        await modal.getByRole('button', { name: 'Approvals and alerts (1)', exact: true }).press('Enter');
        const alerts = page.getByRole('region', { name: 'Approvals and alerts', exact: true });
        await alerts.getByText(approval.text, { exact: true }).waitFor();
        assert.equal(await alerts.getByText(reply.subject, { exact: true }).count(), 0);
        console.log(theme + ' counts one question and one approval beside three blocked tasks.');
      }
      return;
    }
    const api = await mockApi(page, onlyBlocked);
    await open(page);
    await page.getByRole('button', { name: /^What needs me \d+$/ }).click();
    const panel = page.getByRole('dialog', { name: 'What needs me' });
    const fold = (count) => panel.getByRole('button', { name: 'Waiting on others (' + count + ')', exact: true });
    await fold(3).waitFor();
    assert.equal(await fold(3).getAttribute('aria-expanded'), 'false');
    await panel.getByText('You’re all caught up', { exact: true }).waitFor();
    assert.equal(await panel.getByRole('checkbox').count(), 0);
    if (width === 390) {
      await panel.locator('header').getByText('0', { exact: true }).waitFor();
      await picture(page, 'waiting-390-closed');
    }

    await fold(3).focus();
    await page.keyboard.press('Enter');
    assert.equal(await fold(3).getAttribute('aria-expanded'), 'true');
    const target = panel.getByRole('checkbox', { name: /Check the west markers/ });
    await target.waitFor();
    assert.equal(await panel.getByText(/nobody is working on it/).count(), 0);
    if (width === 390) await picture(page, 'waiting-390-open');
    await target.focus();
    await page.keyboard.press('Space');
    await panel.getByText(/nobody is working on it/).waitFor();
    await page.keyboard.press('Space');
    assert.equal(await target.isChecked(), false);
    assert.equal(await panel.getByText(/nobody is working on it/).count(), 0);

    const scroller = panel.locator('.map-questions-scroll');
    await target.evaluate((node) => node.scrollIntoView({ block: 'center' }));
    const position = await target.boundingBox();
    const point = { x: position.x + position.width / 2, y: position.y + position.height / 2 };
    await page.mouse.move(point.x, point.y);
    const arrival = { ...blockedCases[0], task: 't99', title: 'Review the newest soundings' };
    api.update({ ...onlyBlocked, blocked: [arrival, ...blockedCases] });
    await refresh(page);
    await fold(4).waitFor();
    assert.equal(await fold(4).getAttribute('aria-expanded'), 'true');
    assert.deepEqual(await target.boundingBox(), position, 'The checkbox moved after a blocked task arrived');
    assert.equal(await target.evaluate((node, point) => document.elementFromPoint(point.x, point.y) === node, point), true);
    assert.equal(await target.evaluate((node) => document.activeElement === node), true);

    await scroller.evaluate((node) => { node.scrollTop = node.scrollHeight; });
    const atBottom = await target.boundingBox();
    await page.mouse.move(atBottom.x + atBottom.width / 2, atBottom.y + atBottom.height / 2);
    api.update({ ...onlyBlocked, blocked: [blockedCases[1], arrival], trouble: [...blockedTrouble, reply] });
    await refresh(page);
    await fold(2).waitFor();
    assert.equal(await fold(2).getAttribute('aria-expanded'), 'true');
    assert.deepEqual(await target.boundingBox(), atBottom, 'The checkbox moved when earlier and later cards left and a question arrived');
    await panel.getByText('Reopen What needs me to see the new requests.', { exact: true }).waitFor();
    assert.equal(await panel.getByText(reply.subject, { exact: true }).count(), 0);
    await fold(2).focus();
    await page.keyboard.press('Space');
    assert.equal(await fold(2).getAttribute('aria-expanded'), 'false');
    api.update(onlyBlocked);
    const updated = page.waitForResponse(async (response) => new URL(response.url()).pathname === '/api/snapshot' &&
      (await response.json()).blocked.length === onlyBlocked.blocked.length);
    await updated;
    await fold(3).waitFor();
    assert.equal(await fold(3).getAttribute('aria-expanded'), 'false');
    assert.equal(await panel.getByRole('checkbox').count(), 0);
    let submitted;
    api.onCommand((body) => {
      submitted = body;
      const list = { id: body.id, kind: 'unblock', state: 'waiting', check: '8025',
        expires: new Date(Date.parse(now) + 600000).toISOString(),
        items: [{ ...blockedCases[1], ...body.items[0], state: 'waiting' }] };
      api.commands({ waiting: list, recent: [] });
      return { json: { list } };
    });
    await fold(3).click();
    await target.check();
    await panel.getByRole('textbox', { name: 'Reason for selected tasks' }).fill('The field notes are in.');
    assert.equal(submitted, undefined);
    await panel.getByRole('button', { name: 'Prepare', exact: true }).click();
    await panel.getByText('Check number 8025', { exact: true }).waitFor();
    assert.deepEqual(submitted.items, [{ agent: blockedCases[1].agent, task: blockedCases[1].task,
      since: blockedCases[1].since, reason: 'The field notes are in.' }]);
    assert.deepEqual(errors, []);
    console.log('Coast waiting fold at ' + width + 'px: keyboard, redraw state, unchanged checkbox coordinates, and unblock preparation.');
  } catch (error) {
    const drawer = await page.locator('.bay-drawer').allTextContents();
    throw new Error('Waiting check at ' + width + 'px (' + mode + '): ' + error.message +
      '\n' + JSON.stringify({ drawer, errors }), { cause: error });
  } finally {
    await page.close();
  }
}

async function main() {
  await mkdir(output, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  const errors = [];
  try {
    const agentHeaderOnly = process.env.COAST_AGENT_HEADER_ONLY;
    if (process.env.COAST_CONTROLS_ONLY) {
      await checkControlIdentity(browser);
      console.log('Coast controls retain identity and focus across a snapshot and event batch.');
      return;
    }
    if (agentHeaderOnly || !process.env.COAST_CAPTURE_ONLY && !process.env.COAST_COMMANDS_ONLY &&
        !process.env.COAST_WAITING_ONLY && !process.env.COAST_RULES_ONLY) {
      const failures = [];
      for (const width of [1440, 390]) {
        try { await checkAgentHeader(browser, width); } catch (error) { failures.push(error); }
      }
      try { await checkShortAgentDetails(browser); } catch (error) { failures.push(error); }
      if (failures.length) throw new AggregateError(failures, 'Coast agent summaries');
      if (agentHeaderOnly) return;
    }
    if (process.env.COAST_WAITING_ONLY) {
      const failures = [];
      for (const [width, mode] of [[1440, 'count'], [390, 'fold'], [1440, 'fold']]) {
        try {
          await checkWaiting(browser, width, mode);
        } catch (error) {
          failures.push(error);
        }
      }
      if (failures.length) throw new AggregateError(failures, 'Waiting fold and shared count');
      return;
    }
    if (process.env.COAST_RULES_ONLY) {
      const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
      monitor(page, errors);
      await checkRules(page);
      await page.close();
      console.log('Coast Rules passed at 390px and 1440px, including authenticated loading and isolated Escape.');
    } else if (!process.env.COAST_CAPTURE_ONLY && !process.env.COAST_COMMANDS_ONLY) {
      await checkControlIdentity(browser);
      const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
      monitor(page, errors);
      page.setDefaultTimeout(20000);
      await trackDraws(page);
      const api = await mockApi(page, provisional);
      await checkViews(page, api);
      await page.close();
      console.log('Coast passed: agent work, visible-only polling, late-answer handling, activity, keyboard focus, and courier details.');
    }
    if (!process.env.COAST_CAPTURE_ONLY && !process.env.COAST_RULES_ONLY) {
      for (const width of [1440, 390]) {
        const page = await browser.newPage({ viewport: { width, height: width === 390 ? 844 : 900 },
          reducedMotion: 'reduce', permissions: ['clipboard-read', 'clipboard-write'] });
        monitor(page, errors);
        page.setDefaultTimeout(12000);
        await checkUnblock(page, width);
        await page.close();
      }
      console.log('Coast unblock passed at 1440px and 390px.');
    }
    if (capture) {
      const page = await browser.newPage({ viewport: { width: 1440, height: 850 }, reducedMotion: 'reduce' });
      monitor(page, errors);
      page.setDefaultTimeout(45000);
      await trackDraws(page);
      await captureReal(page);
      console.log(motionLayout ? 'Motion strip verified at 1440x900, 1280x720 and 1024x768, collapsed under 900px.' :
        'Captured-data page verified at 1440px and 1024px.');
    }
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
