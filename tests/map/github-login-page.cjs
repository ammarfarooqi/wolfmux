// Works the page for test_github_page.py. It asks for a change with a "do ..." line and waits for "done".
const assert = require('node:assert/strict');
const { createInterface } = require('node:readline');
const { chromium } = require('playwright');

const [url, theme] = process.argv.slice(2);
const OLD = 'Old login title';
const NEW = 'New login title';
const LINE = theme === 'islands' ? '.wm-event-button' : '.bay-event-log .bay-github-event';
const POLLS_MS = 5000; // Two readings of the snapshot and more of the events.

const answers = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
async function ask(words) {
  console.log('do ' + words);
  assert.equal((await answers.next()).value, 'done');
}

async function main() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    page.setDefaultTimeout(20000);
    const errors = [];
    page.on('pageerror', (error) => errors.push(error.message));
    let loads = 0;
    page.on('load', () => { loads += 1; });

    // A real answer of the server, held back on its way to the page.
    let hold = null;
    await page.route('**/api/events*', async (route) => {
      const response = await route.fetch();
      const body = await response.text();
      if (hold && body.includes(OLD)) {
        const { caught, released } = hold;
        hold = null;
        caught(JSON.parse(body));
        await released;
      }
      await route.fulfill({ response, body });
    });
    function holdNext() {
      let release;
      const released = new Promise((done) => { release = done; });
      const held = new Promise((caught) => { hold = { caught, released }; });
      return { held, release };
    }

    const lines = (text) => page.locator(LINE).filter({ hasText: text });
    const nowhere = (text) => page.waitForFunction((words) => !document.body.textContent.includes(words), text);
    const pullRequestShown = () => page.waitForResponse(async (response) =>
      response.url().includes('/api/snapshot') && (await response.json()).prs?.length === 1);
    const snapshotId = () => page.evaluate(async (key) => {
      const response = await fetch('/api/snapshot', { headers: { 'X-Wolfmux-Map-Key': key } });
      return (await response.json()).github.events_id;
    }, new URL(url).hash.slice('#key='.length));

    await page.goto(url.replace('/#', '/?theme=' + theme + '#'));
    if (theme === 'archipelago') await page.getByRole('button', { name: 'Activity', exact: true }).first().click();
    await pullRequestShown(); // A line comes from a change, so the first state must have been read.
    await ask('says one failed');
    await lines(OLD).first().waitFor();

    // 1. Another login, while an answer with a line of the old one is still on its way.
    const late = holdNext();
    await ask('says one conflict');
    const answer = await late.held;
    const oldId = answer.github.events_id;
    assert.ok(answer.events.some(({ subject }) => subject === OLD), 'the held answer carries an old line');
    await ask('settings two');
    await nowhere(OLD);
    assert.notEqual(await snapshotId(), oldId);
    const arrived = page.waitForResponse((response) => response.url().includes('/api/events'));
    late.release();
    assert.ok((await (await arrived).text()).includes(OLD), 'the late answer reached the page with its old line');
    const end = Date.now() + POLLS_MS;
    while (Date.now() < end) {
      assert.equal(await page.evaluate((title) => document.body.textContent.includes(title), OLD), false,
        'the late answer brought an old line back');
      await page.waitForTimeout(50);
    }
    // The page still reads events, those of the new login.
    await ask('says two failed');
    await lines(NEW).first().waitFor();
    assert.equal(await lines(OLD).count(), 0);

    // 2. Off, and on again with the same login: the old lines stay away, a new one comes.
    await ask('says two quiet');
    await ask('settings off');
    await nowhere(NEW);
    await ask('settings two');
    await pullRequestShown();
    await page.waitForTimeout(POLLS_MS);
    assert.equal(await lines(NEW).count(), 0, 'off and on again brought an old line back');
    await ask('says two failed');
    await lines(NEW).first().waitFor();

    assert.equal(loads, 1, 'the page was never loaded again');
    assert.deepEqual(errors, []);
    console.log('passed');
  } finally {
    await browser.close();
  }
}

main().then(() => process.exit(0), (error) => {
  console.error(error);
  process.exit(1);
});
