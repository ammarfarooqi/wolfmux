import assert from 'node:assert/strict';
import { mkdir, readFile } from 'node:fs/promises';
import { extname, join, resolve, sep } from 'node:path';
import { pathToFileURL } from 'node:url';

const web = resolve(process.argv[2]);
const { chromium } = await import(process.env.PLAYWRIGHT
  ? pathToFileURL(resolve(process.env.PLAYWRIGHT)).href : 'playwright');
const now = Date.parse('2026-12-30T16:45:00Z');
const minutes = (delta) => new Date(now + delta * 60_000).toISOString();
const at = minutes(-50);
const origin = 'http://127.0.0.1:35129';
const confirm = 'env WOLFMUX_HOME=/fixture/wolfmux teamctl map confirm';
const output = process.env.MAP_SCREENSHOTS;
const types = {
  '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript',
  '.mjs': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png',
};
const option = (label, effect) => ({ label, effect });
const row = (number, fields) => ({
  project: 'newsletter', id: 'm' + number, digest: number.toString(16).padStart(64, '0'),
  waiting_on: 'human', team_label: 'Newsletter', at: minutes(-51 + number),
  status: 'open', kind: 'decision', asker: 'newsletter.lead', tier: 'human',
  task: '', task_state: '', subject: fields.action, body: 'Original note.',
  ...(fields.kind === 'legacy' ? {} : { reply_label: 'Your reply' }), ...fields,
});
const digest = row(1, {
  action: 'Decide when to send the digest', why: 'You set the delivery time for Friday.',
  subject: 'Newsletter delivery', at: minutes(-95),
  context: ['The draft is ready for 40 subscribers.', 'Most readers open mail before lunch.'],
  deadline_at: minutes(75), fallback: 'We send Friday at 09:00.', default_option_index: 0,
  options: [option('Morning', 'Send Friday at 09:00.'), option('Noon', 'Send Friday at 12:00.')],
  task: 't52', task_state: 'in_progress', body: 'The Friday digest is ready. <b>Literal note</b>',
});
const approval = row(2, {
  team_label: 'Design desk', kind: 'approval', action: 'Approve a test email', at: minutes(-123),
  why: 'Only you can authorize a test send.',
  context: ['One copy goes to the design team.', 'Customers won’t receive it.'],
  options: [option('Approve', 'Send one test now.'), option('Decline', 'Keep it in drafts.')],
});
const written = row(3, {
  team_label: 'Studio tools', kind: 'question', action: 'Name the new workspace', at: minutes(-79),
  why: 'You choose the name everyone sees.',
  context: ['The team needs a shared project space.', 'You can rename it later.'],
  reply_label: 'Workspace name', reply_hint: 'Enter a name',
});
const legacy = row(8, {
  team_label: 'Field notes', kind: 'legacy', title: 'Spring trail guide for the visitor center',
  subject: 'Spring trail guide for the visitor center', at: minutes(-1740),
  body: '<img src="/never-a-request.png"> Keep the trail guide up to date.',
});
const longer = row(9, {
  team_label: 'Web publishing',
  action: 'Decide if the public sign-up page should use the proposed consent text',
  why: 'Only you can approve changes to the wording visitors see before they first sign up for the monthly newsletter.',
  context: [
    'The current notice lists all types of mail together. The new version separates updates from event invitations.',
    'The new wording fits on small screens. The design team tested the page on phones, tablets and laptop browsers.',
  ],
  deadline_at: minutes(45), fallback: 'We’ll leave the current notice in place until the next scheduled website update on Friday.',
  default_option_index: 1,
  options: [
    option('Use the revised consent text', 'Show separate choices for news and event invitations online.'),
    option('Keep the current notice live', 'Keep the existing sign-up text in place until Friday’s edit.'),
    option('Ask for a shorter first line', 'Ask the editor to shorten the first line for another review.'),
  ],
});
const extras = [
  ['Choose a cover photo', 'Harbor', 'Pier'], ['Approve a longer trial', 'Extend', 'Keep as is'],
  ['Review the welcome note', 'Approve', 'Revise'], ['Pick the next subject', 'Design', 'Music'],
].map(([action, first, second], index) => row(index + 4, {
  action, why: 'The final choice is yours.',
  context: ['Both options are ready.', 'The team can start after your reply.'],
  options: [option(first, 'Use this option.'), option(second, 'Use the alternative.')],
}));
const blocked = ['Review print proofs', 'Arrange hosting', 'Check page links'].map((title, index) => ({
  task: 't' + (61 + index), title, agent: 'newsletter/dock/lead', since: at,
  project: 'newsletter', team: 'dock', role: 'lead',
}));

function receipt(request, fields) {
  const closed = { ...request, ...fields };
  delete closed.body;
  return closed;
}

const scenarios = {
  a: [digest, approval, written],
  b: [digest],
  c: [digest, approval, written, ...extras],
  d: [],
  e: [digest, approval],
  f: [legacy],
  g: [written],
  h: [longer],
  i: [digest, approval],
  j: [digest],
  k: [],
  l: [digest],
  m: [digest, approval],
  n: [digest, approval],
  o: [digest, approval],
  p: [digest, approval, written],
  q: [digest],
  r: [digest, approval],
  s: [digest],
};

async function visible(locator) {
  await locator.waitFor({ state: 'visible' });
}

function card(dialog, request) {
  return dialog.getByRole('heading', { name: request.action ?? request.title, exact: true })
    .locator('xpath=ancestor::*[@data-question-key][1]');
}

function choice(scope, label) {
  return scope.getByRole('button', { name: new RegExp('\\b' + label + '\\b') });
}

function fold(scope, label) {
  return scope.getByText(label, { exact: true });
}

function count(dialog, expected) {
  return visible(dialog.locator('header').getByText(String(expected), { exact: true }));
}

async function top(locator) {
  return (await locator.boundingBox()).y;
}

async function insideCard(locator) {
  await locator.waitFor({ state: 'attached' });
  assert.ok(await locator.evaluate((element) => {
    const card = element.closest('[data-question-key]');
    const item = element.getBoundingClientRect();
    const bounds = card.getBoundingClientRect();
    const viewport = card.closest('.map-questions-scroll').getBoundingClientRect();
    return item.height > 0 && item.top >= Math.max(bounds.top, viewport.top) &&
      item.bottom <= Math.min(bounds.bottom, viewport.bottom);
  }), (await locator.textContent()) + ' fits inside the card before interaction');
}

async function contrast(locator) {
  const ratio = await locator.evaluate((node) => {
    const parse = (color) => color.match(/[\d.]+/g).map(Number);
    const compose = (above, below) => {
      const alpha = above[3] ?? 1;
      return below.map((channel, index) => alpha * above[index] + (1 - alpha) * channel);
    };
    const layers = [];
    for (let layer = node; layer; layer = layer.parentElement) {
      layers.unshift(parse(getComputedStyle(layer).backgroundColor));
    }
    const background = layers.reduce((base, layer) => compose(layer, base), [255, 255, 255]);
    const foreground = compose(parse(getComputedStyle(node).color), background);
    const lum = (channels) => channels.map((channel, index) => {
      const srgb = channel / 255;
      const linear = srgb <= 0.04045 ? srgb / 12.92 : ((srgb + 0.055) / 1.055) ** 2.4;
      return linear * [0.2126, 0.7152, 0.0722][index];
    }).reduce((sum, channel) => sum + channel, 0);
    const light = lum(foreground);
    const dark = lum(background);
    return (Math.max(light, dark) + 0.05) / (Math.min(light, dark) + 0.05);
  });
  assert.ok(ratio >= 4.5, `contrast for ${await locator.textContent()} is ${ratio.toFixed(2)}:1`);
}

async function screenshot(page, scene, width) {
  const heights = { b: [844, 930], o: [844, 930], a: [1276, 1330], c: [2050, 2104], d: [844, 900], f: [844, 900], i: [970, 1000], j: [844, 900] };
  if (!output || !heights[scene]) return;
  const size = page.viewportSize();
  await page.waitForFunction(() => window.requestFixtureDraws >= 12, null, { timeout: 15000 });
  await page.setViewportSize({ width, height: heights[scene][width === 390 ? 0 : 1] });
  await page.locator('.map-questions-scroll').evaluate((node) => { node.scrollTop = 0; });
  await page.screenshot({ path: join(output, `${scene}-${width}.png`) });
  await page.setViewportSize(size);
}

async function common(dialog, width) {
  const { w, scrollWidth, clientWidth, scrollerOverflow, undersized } = await dialog.evaluate((node) => ({
    w: node.getBoundingClientRect().width, scrollWidth: node.scrollWidth, clientWidth: node.clientWidth,
    scrollerOverflow: node.querySelector('.map-questions-scroll').scrollWidth -
      node.querySelector('.map-questions-scroll').clientWidth,
    undersized: Array.from(node.querySelectorAll('button, summary, textarea, input, a[href]')).flatMap((el) => {
      const target = el.matches('input[type=checkbox]') ? el.closest('label') ?? el : el;
      const { width, height } = target.getBoundingClientRect();
      return width && height && (width < 44 || height < 44)
        ? [{ label: el.textContent.trim() || el.getAttribute('aria-label'), width, height }] : [];
    }),
  }));
  assert.ok(w <= Math.min(620, width - 16), 'dialog fits the approved width');
  assert.ok(scrollWidth <= clientWidth + 2 && scrollerOverflow <= 2, 'dialog has no horizontal overflow');
  assert.deepEqual(undersized, [], 'visible controls are at least 44 × 44 CSS px');
}

async function run(browser, scene, width, theme = 'archipelago') {
  const viewport = { width, height: width === 390 ? 844 : 930 };
  const page = await browser.newPage({ viewport, reducedMotion: 'reduce', timezoneId: 'UTC', serviceWorkers: 'block' });
  await page.clock.setFixedTime(now);
  page.setDefaultTimeout(12000);
  if (output) await page.addInitScript(() => {
    window.requestFixtureDraws = 0;
    const { prototype } = WebGL2RenderingContext;
    const draw = prototype.drawElements;
    prototype.drawElements = function (...args) {
      window.requestFixtureDraws += 1;
      return draw.apply(this, args);
    };
  });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  let asks = scenarios[scene];
  let receipts = [];
  let waiting = null;
  let recent = scene === 's' ? [{
    id: 'past-list', kind: 'answer', state: 'finished', check: '7146',
    items: [{ ...legacy, answer: 'The previous reply.', state: 'done', at: minutes(-2) }],
  }] : [];
  const alertRows = [
    { kind: 'approval', text: 'The print desk requests permission', since: at },
    { kind: 'lead_down', text: 'The night shift lead is down', since: at },
  ];
  const alerts = alertRows.slice(0, scene === 'j' ? 2 : scene === 'k' ? 1 : 0);
  const prepared = [];
  const feed = () => ({ asks, receipts, count: asks.length, more: false, unread: [],
    refused_characters: [[0, 9], [11, 31], [127, 159], [847, 847]] });
  await page.route('**/*', (route) => route.abort('blockedbyclient'));
  await page.route(origin + '/**', async (route) => {
    const path = new URL(route.request().url()).pathname;
    const json = (value) => route.fulfill({ json: value });
    if (path === '/api/asks') return json(feed());
    if (path === '/api/snapshot') return json({
      at: minutes(0), served_at: minutes(0), trouble: alerts, problems: [], blocked, recent_events: [],
      human_requests: feed(),
      projects: [{ id: 'newsletter', teams: [{
        id: 'newsletter/dock', name: 'Newsletter', state: 'running', is_hub: true,
        counts: { open: 0, in_progress: 0, done_today: 0 },
        agents: [{ id: 'newsletter/dock/lead', role: 'lead', kind: 'lead', state: 'running', tasks: [] }],
      }] }],
    });
    if (path === '/api/events') return json({ events: [], cursor: 'fixture', received_at: minutes(0) });
    if (path === '/api/coming') return json({ items: [] });
    if (path === '/api/commands') {
      if (route.request().method() === 'GET') return json({ confirm_command: confirm, waiting, recent });
      const data = route.request().postDataJSON();
      prepared.push(data);
      const sources = data.kind === 'answer' ? asks : blocked;
      waiting = { id: data.id, kind: data.kind, check: '4821', state: 'waiting',
        created: minutes(0), expires: minutes(10),
        items: data.items.map((item) => ({
          ...sources.find((row) => (row.id ?? row.task) === (item.id ?? item.task)), ...item, state: 'pending',
        })),
      };
      return json({ confirm_command: confirm, list: waiting });
    }
    const name = path === '/' ? 'index.html' : path.match(/^\/assets\/([\w./-]+)$/)?.[1];
    const file = name && resolve(web, name);
    if (file?.startsWith(web + sep)) {
      try {
        return await route.fulfill({ body: await readFile(file), contentType: types[extname(file)] ?? 'application/octet-stream' });
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
    }
    return route.fulfill({ status: 404, body: 'Not found' });
  });
  try {
    await page.goto(origin + '/?theme=' + theme + '#key=fixture-key');
    if (alerts.length) {
      const primary = page.getByRole('button', { name: 'What needs me ' + (asks.length + alerts.length), exact: true });
      const indicator = primary.locator('.map-questions-alert-indicator');
      await visible(indicator);
      const alertEntry = page.getByRole('button', { name: 'Approvals and alerts (' + alerts.length + ')', exact: true });
      const alertBox = await alertEntry.boundingBox();
      assert.ok(alertBox && alertBox.width >= 44 && alertBox.height >= 44, 'the separate alert entry is a 44 px tap target');
      assert.equal(await primary.getAttribute('aria-describedby'), await indicator.getAttribute('id'));
      assert.equal(await indicator.textContent(), alerts.length === 1 ? '1 approval or alert' : '2 approvals and alerts');
      assert.ok(await primary.evaluate((button) => {
        const controls = button.closest('.bay-controls').getBoundingClientRect();
        const left = document.querySelector('.bay-header').getBoundingClientRect();
        return controls.left >= left.right || controls.top >= left.bottom;
      }), 'the request count and alert marker fit beside the other map controls');
    }
    await page.locator('.map-questions-entry').click();
    const dialog = page.locator('.map-questions-dialog[open]');
    await visible(dialog);
    await visible(dialog.getByRole('heading', { name: 'What needs me', exact: true }));
    await visible(page.locator('.map-questions-entry').getByText(String(asks.length + alerts.length), { exact: true }));
    assert.equal(await page.getByRole('button', { name: /^Questions for you/ }).count(), 0);
    const first = card(dialog, asks[0] ?? digest);
    const second = card(dialog, approval);
    if (scene === 'a') {
      await visible(first.getByText(digest.why));
      await visible(choice(first, 'Morning').getByText('Recommended'));
      await visible(choice(first, 'Morning').getByText('Applies at 18:00'));
      await visible(second.getByText('Waits until you answer'));
      await visible(card(dialog, written).getByRole('textbox', { name: written.reply_label }));
      await contrast(first.getByText(digest.why));
      await contrast(choice(first, 'Morning').getByText('Recommended'));
      await contrast(first.getByText('No reply by 18:00?', { exact: true }));
      await screenshot(page, scene, width);
    } else if (scene === 'b') {
      await fold(first, 'Details').click();
      await visible(first.getByText(digest.body, { exact: true }));
      await visible(first.getByText(digest.id, { exact: true }));
      await visible(first.getByText(digest.task, { exact: true }));
      assert.equal(await first.locator('b').count(), 0, 'original note is text');
      await fold(first, 'Details').click();
      const morning = choice(first, 'Morning');
      await morning.click();
      await visible(dialog.getByText('1 answer ready, not sent yet', { exact: true }));
      const revised = { ...digest, action: 'Decide when to send the revised digest', digest: 'f'.repeat(64) };
      asks = [revised];
      await first.getByText(/This question changed/).waitFor({ timeout: 15000 });
      assert.ok(await morning.isDisabled());
      assert.equal(await dialog.getByRole('button', { name: 'Prepare answers' }).count(), 0);
      const review = first.getByRole('button', { name: 'Review updated request' });
      await insideCard(first.getByText(/This question changed/));
      await insideCard(review);
      assert.ok(await first.evaluate((card) => {
        const notice = card.querySelector('.map-questions-card-status').getBoundingClientRect();
        const left = card.getBoundingClientRect().left + card.clientLeft;
        return notice.left <= left + 1 && notice.right >= left + card.clientWidth - 1;
      }), 'the sticky notice covers the controls beneath across the card');
      await screenshot(page, scene, width);
      await visible(first.getByText('Draft: Morning', { exact: true }));
      await review.click();
      const updated = card(dialog, revised);
      await fold(updated, 'Details').click();
      await visible(updated.getByText('Previous draft', { exact: true }));
      assert.equal(await choice(updated, 'Morning').getAttribute('aria-pressed'), 'false');
    } else if (scene === 'c') {
      const launch = fold(dialog, 'Show 2 more requests');
      await visible(launch);
      assert.equal(await dialog.locator('[data-question-key]:visible').count(), 5);
      await screenshot(page, scene, width);
      await launch.click();
      assert.equal(await dialog.locator('[data-question-key]:visible').count(), 7);
      await dialog.getByRole('button', { name: 'Waiting on others (3)', exact: true }).click();
      await visible(dialog.getByText(blocked[0].title, { exact: true }));
      await dialog.getByRole('checkbox', { name: /Review print proofs/ }).check();
      await dialog.getByRole('textbox', { name: 'Reason for selected tasks' }).fill('Ready to review.');
      await common(dialog, width);
      await dialog.getByRole('button', { name: 'Prepare', exact: true }).click();
      await visible(dialog.getByRole('heading', { name: 'This will unblock 1 task as you:' }));
      await visible(dialog.getByText(/^Open a new Terminal window\./));
      assert.equal(prepared.length, 1);
      assert.equal(prepared[0].kind, 'unblock');
      assert.equal(prepared[0].items[0].task, blocked[0].task);
      return;
    } else if (scene === 'd') {
      await visible(dialog.getByText('You’re all caught up', { exact: true }));
      await visible(dialog.getByRole('button', { name: 'Waiting on others (3)', exact: true }));
      await screenshot(page, scene, width);
    } else if (scene === 'e') {
      await visible(second);
      const details = fold(second, 'Details');
      await details.click();
      const before = await top(second);
      asks = [approval];
      receipts = [receipt(digest, {
        status: 'answered', answer: 'Morning', answered_at: minutes(-13),
        next_step: digest.options[0].effect,
      })];
      await first.getByText(/Answer sent|Sent at/).first().waitFor({ timeout: 15000 });
      await visible(first.getByText(receipts[0].next_step, { exact: true }).first());
      assert.equal(await top(second), before, 'confirmed receipt preserves the next slot to 0 px');
      await visible(second.getByText(approval.body, { exact: true }));
      await fold(first, 'Details').click();
      await visible(first.getByText(digest.body, { exact: true }));
      await count(dialog, 1);
      asks = [];
      receipts.unshift(receipt(approval, { status: 'answered', answered_at: minutes(-1) }));
      await dialog.locator('header').getByText('0', { exact: true }).waitFor({ timeout: 15000 });
      assert.equal(await second.getByText(/Answer sent|Sent at/).count(), 0,
        'an answered closure without confirmed Map provenance never says Sent');
    } else if (scene === 'f') {
      await visible(first.getByText('Sent before action lines were required'));
      assert.equal(await first.getByRole('textbox').count(), 0, 'legacy reply starts folded');
      await screenshot(page, scene, width);
      await fold(first, 'Details').click();
      await visible(first.getByText(legacy.body, { exact: true }));
      await visible(first.getByRole('textbox'));
      assert.equal(await first.locator('img').count(), 0, 'legacy note is text');
    } else if (scene === 'g') {
      const editor = first.getByRole('textbox', { name: written.reply_label });
      const add = first.getByRole('button', { name: 'Add reply', exact: true });
      await visible(editor);
      assert.ok(await add.isDisabled());
      await visible(first.getByText('Enter text to continue'));
      await contrast(add);
      for (let index = 0; index < 6; index += 1) {
        if (await editor.evaluate((node) => node === document.activeElement)) break;
        await page.keyboard.press('Tab');
      }
      assert.deepEqual(await editor.evaluate((node) => {
        const css = getComputedStyle(node);
        return [node === document.activeElement, css.outlineWidth, css.outlineOffset];
      }), [true, '3px', '2px']);
      const original = await editor.elementHandle();
      const cdp = await page.context().newCDPSession(page);
      await cdp.send('Input.imeSetComposition', { text: 'に', selectionStart: 1, selectionEnd: 1 });
      const next = page.waitForResponse((response) => response.url().endsWith('/api/asks') ||
        response.url().endsWith('/api/snapshot'), { timeout: 15000 });
      asks = [written, digest];
      await next;
      await cdp.send('Input.insertText', { text: '日' });
      assert.equal(await original.evaluate((node) => node.value), '日', 'the original field receives the IME commit');
      assert.equal(await editor.inputValue(), '日', 'the committed answer survives the deferred redraw');
      assert.equal(await card(dialog, digest).count(), 0, 'new requests stay out until the next open');
      assert.equal(await add.isDisabled(), false, 'valid written reply is ready to add');
      await common(dialog, width);
      await editor.fill('  日  ');
      await add.click();
      await dialog.getByRole('button', { name: 'Prepare answers', exact: true }).click();
      await visible(dialog.getByText(/confirm in (your own )?Terminal/i).first());
      assert.equal(prepared[0].items[0].answer, '  日  ', 'Prepare sends the original draft for the write check');
      return;
    } else if (scene === 'h') {
      const recommendation = choice(first, longer.options[0].label);
      const timed = choice(first, longer.options[1].label);
      const alternative = choice(first, longer.options[2].label);
      await visible(recommendation.getByText('Recommended'));
      await visible(timed.getByText('Applies at 17:30'));
      assert.equal(await recommendation.getByText(/Applies at/).count(), 0);
      assert.ok(await top(timed) > await top(recommendation), 'long choices stack');
      const before = await top(fold(first, 'Details'));
      for (const option of [recommendation, timed, alternative]) {
        await option.click();
        assert.equal(await option.getAttribute('aria-pressed'), 'true');
        assert.equal(await top(fold(first, 'Details')), before, 'choice keeps Details at the same height');
      }
    } else if (scene === 'i' || scene === 'o') {
      await choice(first, 'Morning').click();
      await choice(second, 'Decline').click();
      await visible(dialog.getByText('2 answers ready, not sent yet', { exact: true }));
      const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
      await visible(prepare);
      if (scene === 'i') await screenshot(page, scene, width);
      await page.setViewportSize({ width, height: 650 });
      const before = await top(prepare);
      const scrolled = await dialog.locator('.map-questions-scroll').evaluate((node) => {
        node.scrollTop = node.scrollHeight;
        return node.scrollTop;
      });
      assert.ok(scrolled, 'the cards scrolled under the bar');
      assert.equal(await top(prepare), before, 'ready bar stays pinned to 0 px');
      assert.equal(prepared.length, 0, 'choosing creates drafts only');
      await count(dialog, 2);
      await common(dialog, width);
      const prepareResponse = page.waitForResponse((response) => response.url().endsWith('/api/commands') &&
        response.request().method() === 'POST' && response.ok());
      await prepare.click();
      await prepareResponse;
      await visible(page.getByText(/confirm in (your own )?Terminal/i).first());
      assert.deepEqual(prepared[0]?.items, [digest, approval].map(({ project, id, digest }, index) =>
        ({ project, id, digest, answer: index ? 'Decline' : 'Morning' })));
      assert.equal(prepared.length, 1, 'Prepare creates one list');
      assert.equal(await page.getByText(/Answer sent|Sent at/).count(), 0, 'preparation is not a receipt');
      const confirmed = {
        ...waiting, state: 'finished',
        items: waiting.items.map((item, index) => ({
          ...item, state: scene === 'o' && index ? 'skipped' : 'done', at: minutes(0),
          text: scene === 'o' && index ? 'The question changed before confirmation.' : '',
        })),
      };
      recent = [confirmed];
      waiting = null;
      // The commands result can arrive before the question feed has caught up.
      if (scene === 'i') {
        await first.getByText(/Answer sent/).waitFor({ timeout: 15000 });
        await count(dialog, 0);
      } else {
        await visible(dialog.getByRole('heading', { name: 'Results', exact: true }));
        await visible(dialog.getByText('Sent.', { exact: true }));
        await visible(dialog.getByText('Skipped. The question changed before confirmation.', { exact: true }));
        await screenshot(page, scene, width);
        await dialog.getByRole('button', { name: 'Back to questions' }).click();
        await visible(second.getByText('Pick a reply again.', { exact: true }));
        await count(dialog, 1);
      }
      assert.equal(prepared.length, 1, 'the page never sends another command to deliver the reply');
      return;
    } else if (scene === 'l') {
      const unavailable = 'This request belongs to a project that cannot receive replies. '
        + 'The owner of that project needs to restore the request route and confirm that the linked task can still accept a decision. '
        + 'Your team can contact the requester while the route is unavailable.';
      asks = [{ ...digest, answer_unavailable_reason: unavailable }];
      await insideCard(first.getByText(unavailable, { exact: true }));
      await count(dialog, 1);
      assert.equal(await choice(first, 'Morning').isDisabled(), true);
      assert.equal(await first.getByRole('button', { name: 'Write my own reply' }).isDisabled(), true);
    } else if (scene === 'm') {
      await choice(first, 'Morning').click();
      await choice(second, 'Decline').click();
      await first.getByRole('button', { name: 'Write my own reply' }).click();
      await first.getByRole('textbox').fill('Choose a different time.');
      const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
      assert.equal(await prepare.isDisabled(), true, 'an unadded reply blocks preparation');
      await visible(dialog.getByText('Add your written reply before preparing answers.', { exact: true }));
      assert.equal(await choice(first, 'Morning').getAttribute('aria-pressed'), 'false');
      assert.deepEqual(prepared, []);
      await first.getByRole('button', { name: 'Add reply' }).click();
      await prepare.click();
      await visible(dialog.getByRole('heading', { name: 'Ready to send 2 answers after you confirm:' }));
      assert.deepEqual(prepared[0].items.map(({ answer }) => answer), ['Decline', 'Choose a different time.']);
      return;
    } else if (scene === 'n') {
      asks = [{ ...digest, digest: 'e'.repeat(64) }, approval];
      await visible(first.getByText(/This question changed/));
      const declined = choice(second, 'Decline');
      await declined.scrollIntoViewIfNeeded();
      const before = [await top(second), await top(declined)];
      await declined.click();
      assert.equal(await declined.getAttribute('aria-pressed'), 'true');
      assert.deepEqual([await top(second), await top(declined)], before, 'click preserves card and control positions at 0 px');
    } else if (scene === 'p') {
      await choice(first, 'Morning').click();
      await choice(second, 'Decline').click();
      const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
      await prepare.click();
      await visible(dialog.getByRole('heading', { name: 'Ready to send 2 answers after you confirm:' }));
      recent = [{ ...waiting, state: 'finished', items: waiting.items.map((item, index) => ({
        ...item, state: index ? 'failed' : 'done', at: minutes(0), text: index ? 'Try this request again.' : '',
      })) }];
      waiting = null;
      await visible(dialog.getByText('Failed. Try this request again.', { exact: true }));
      await dialog.getByRole('button', { name: 'Back to questions' }).click();
      const third = card(dialog, written);
      await third.getByRole('textbox').fill('Harbor workroom');
      await third.getByRole('button', { name: 'Add reply' }).click();
      assert.equal(await prepare.isEnabled(), true, 'a failed option does not block preparing another reply');
      await visible(second.getByText('Pick a reply again.', { exact: true }));
      assert.equal(await choice(second, 'Decline').getAttribute('aria-pressed'), 'false');
      assert.equal(await second.getByRole('textbox').count(), 0);
      await prepare.click();
      await visible(dialog.getByRole('heading', { name: 'Ready to send 1 answer after you confirm:' }));
      assert.deepEqual(prepared[1].items, [{ project: written.project, id: written.id, digest: written.digest, answer: 'Harbor workroom' }]);
      return;
    } else if (scene === 'q') {
      const draft = '  Send at sunrise after a second review.  ';
      await first.getByRole('button', { name: 'Write my own reply' }).click();
      await first.getByRole('textbox').fill(draft);
      await choice(first, 'Noon').click();
      assert.equal(await choice(first, 'Noon').getAttribute('aria-pressed'), 'true');
      await fold(first, 'Details').click();
      assert.equal(await first.getByText('Previous draft', { exact: true }).count(), 1, 'an option keeps the typed draft');
      assert.equal(await first.locator('.map-questions-original').last().textContent(), draft);
      await first.getByRole('button', { name: 'Use previous draft', exact: true }).click();
      assert.equal(await first.getByRole('textbox').inputValue(), draft);
      assert.equal(await choice(first, 'Noon').getAttribute('aria-pressed'), 'false');
      const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
      assert.equal(await prepare.isDisabled(), true);
      await first.getByRole('button', { name: 'Add reply' }).click();
      await prepare.click();
      await visible(dialog.getByRole('heading', { name: 'Ready to send 1 answer after you confirm:' }));
      assert.equal(prepared[0].items[0].answer, draft);
      return;
    } else if (scene === 'r') {
      const revised = { ...digest, digest: 'e'.repeat(64) };
      asks = [revised, approval];
      await visible(first.getByText(/This question changed/));
      const oldSize = await first.boundingBox();
      const wider = width === 390;
      await page.setViewportSize({ width: wider ? 1440 : 390, height: wider ? 930 : 844 });
      await first.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
      const newSize = await first.boundingBox();
      assert.notEqual(newSize.width, oldSize.width, 'the viewport crosses a card width');
      assert.notEqual(newSize.height, oldSize.height, 'a card releases its old frozen height after resize');
      assert.equal(await first.evaluate((element) => element.scrollHeight - element.clientHeight), 0);
      const declined = choice(second, 'Decline');
      await declined.scrollIntoViewIfNeeded();
      const before = [await top(second), await top(declined)];
      asks = [{ ...revised, task_state: 'closed' }, approval];
      await visible(first.getByText('Linked task closed', { exact: true }));
      assert.deepEqual([await top(second), await top(declined)], before, 'background redraw preserves the new positions at 0 px');
      await declined.click();
      assert.equal(await declined.getAttribute('aria-pressed'), 'true');
      assert.deepEqual([await top(second), await top(declined)], before, 'click preserves the new positions at 0 px');
      return;
    } else if (scene === 's') {
      await dialog.getByText('Previous lists', { exact: true }).click();
      await dialog.getByRole('button', { name: 'View results for 7146', exact: true }).click();
      const results = dialog.getByRole('heading', { name: 'Results', exact: true });
      await visible(results);
      assert.equal(await results.evaluate((heading) => heading === document.activeElement), true);
      await visible(dialog.getByText('The previous reply.', { exact: true }));
      await visible(dialog.getByText('Sent.', { exact: true }));
      await dialog.getByRole('button', { name: 'Back to questions', exact: true }).click();
      await visible(first);
    } else {
      const label = 'Approvals and alerts (' + alerts.length + ')';
      const entry = page.getByRole('button', { name: label, exact: true }).first();
      await entry.waitFor({ state: 'attached' });
      const alertLink = dialog.getByRole('button', { name: label, exact: true });
      await visible(alertLink);
      await count(dialog, asks.length + alerts.length);
      if (!asks.length) assert.equal(await dialog.getByText('You’re all caught up', { exact: true }).count(), 0);
      await screenshot(page, scene, width);
      await alertLink.press('Enter');
      const drawer = page.getByRole('region', { name: 'Approvals and alerts' });
      for (const alert of alerts) await visible(drawer.getByText(alert.text, { exact: true }));
      assert.equal(await drawer.getByText(/^Waiting on others/).count(), 0);
      assert.equal(await dialog.count(), 0, 'the alert drawer is reachable by keyboard');
      return;
    }
    await count(dialog, asks.length);
    await common(dialog, width);
  } finally {
    try {
      assert.deepEqual(errors, []);
    } finally {
      await page.close();
    }
  }
}

const browser = await chromium.launch({
  headless: true, executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
  args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
});
try {
  if (output) await mkdir(output, { recursive: true });
  for (const width of [390, 1440]) {
    for (const scene of process.env.WOLFMUX_SCENES ?? Object.keys(scenarios)) {
      const bothThemes = scene === 'n' || scene === 'r';
      for (const theme of bothThemes ? ['archipelago', 'islands'] : ['archipelago']) {
        const label = `${scene} ${width}${bothThemes ? ' ' + theme : ''}`;
        try {
          await run(browser, scene, width, theme);
          console.log(`${label}: PASS`);
        } catch (error) {
          process.exitCode = 1;
          console.error(`${label}: FAIL — ${error.message}`);
        }
      }
    }
  }
} finally {
  await browser.close();
}
