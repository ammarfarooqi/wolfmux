// The real page against the real server, for tests/map-term.sh, which plays the human and the agent.
// It says a word on stdout when a step is ready and goes on when a line comes back on stdin.
// Run: node term-page.cjs ORIGIN KEY WIDTH SCREENSHOT_DIR [switch|app|touch]
const assert = require('node:assert/strict');
const { createInterface } = require('node:readline');
const { chromium } = require('playwright');
const { selectMapAgent } = require('./map-search-page.cjs');

const [origin, key, width, output, scenario] = process.argv.slice(2);
const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();

async function step(words) {
  console.log(words);
  assert.equal((await lines.next()).value, 'go', 'the test ended early after: ' + words);
}

async function openPage(context, errors) {
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  page.on('pageerror', (error) => errors.push(error.message));
  await page.addInitScript(() => {
    window.blocked = [];
    window.addEventListener('securitypolicyviolation', (event) => window.blocked.push(event.violatedDirective));
  });
  await page.goto(`${origin}/?theme=archipelago#key=${key}`);
  return page;
}

async function run(browser) {
  const errors = [];
  const context = await browser.newContext({ viewport: { width: Number(width), height: width === '390' ? 844 : 900 } });
  const page = await openPage(context, errors);
  try {
    await selectMapAgent(page, 'reader');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor({ state: 'visible' });
    await picture.press('Enter');
    const code = page.getByText(/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/);
    await code.waitFor();
    await step('code ' + await code.innerText());

    const rows = page.locator('.xterm-rows');
    await rows.getByText('reader ready').waitFor();
    await page.getByText(/Map terminals are open until \d{2}:\d{2}/).waitFor();
    await page.getByRole('textbox', { name: 'Agent terminal' }).focus();
    await page.keyboard.type('hello');
    for (const name of ['Enter', 'Control+b', 'ArrowUp']) await page.keyboard.press(name);
    await step('typed');
    await rows.getByText('ANSWER-42').waitFor();
    await page.screenshot({ path: `${output}/terminal-${width}.png` });

    const screen = await page.locator('.xterm-screen').boundingBox();
    await page.mouse.move(screen.x + screen.width / 2, screen.y + screen.height / 2);
    const box = page.getByRole('textbox', { name: 'Agent terminal' });
    for (const mode of ['off', 'on without SGR', 'on', 'on, no focus', 'on, a script', 'on, clicks', 'reset']) {
      await step('wheel ' + mode);
      await rows.getByText('MODE ' + mode + '.').waitFor();
      if (mode === 'on, a script') {
        await page.locator('.xterm-screen').evaluate((element) => {
          for (let n = 0; n < 5; n += 1) element.dispatchEvent(new WheelEvent('wheel',
            { bubbles: true, cancelable: true, deltaY: -120 }));
        });
      } else if (mode === 'on, clicks') {
        await page.mouse.down();
        await page.mouse.move(screen.x + screen.width / 3, screen.y + screen.height / 3);
        await page.mouse.up();
      } else {
        if (mode === 'on, no focus') await box.evaluate((element) => element.blur());
        for (const turn of [-120, 120]) {
          await page.mouse.wheel(0, turn);
          await page.waitForTimeout(150);
        }
        await box.focus();
      }
      await step('wheeled');
    }

    await step('refuse');
    await page.keyboard.press('z');
    await page.getByText(/Nothing was typed\./).first().waitFor();
    await step('refused');
    await page.getByRole('textbox', { name: 'Agent terminal' }).focus();
    await page.keyboard.press('y');
    await step('typed again');

    const other = await openPage(context, errors);
    await other.getByText(/Terminals are open in another tab until \d{2}:\d{2}/).waitFor();
    await other.getByRole('button', { name: 'Lock', exact: true }).click();
    await page.getByText(/locked/i).first().waitFor();
    await page.mouse.wheel(0, -120);
    await page.waitForTimeout(300);
    await step('locked');
    for (const each of [page, other]) assert.deepEqual(await each.evaluate(() => window.blocked), []);
    assert.deepEqual(errors, []);
    console.log('done');
  } catch (error) {
    await page.screenshot({ path: `${output}/failed-${width}.png` }).catch(() => {});
    console.error(errors, (await page.locator('body').innerText().catch(() => '')).slice(0, 1500));
    throw error;
  }
}

// The Mac app's switch is on: a press opens the screen with no code, also after a reload, until it is off.
async function runWithTheSwitch(browser) {
  const errors = [];
  const context = await browser.newContext({ viewport: { width: Number(width), height: 900 } });
  const page = await openPage(context, errors);
  const code = page.getByText(/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/);
  const press = async () => {
    await selectMapAgent(page, 'reader');
    await page.getByLabel('Agent screen').getByText('reader ready').waitFor();
    const opened = page.waitForResponse((answer) => answer.url().endsWith('/api/term/open'));
    await page.getByLabel('Agent screen').press('Enter');
    assert.equal((await opened).status(), 200);
    await page.locator('.xterm-helper-textarea:focus').waitFor({ state: 'attached' });  // By itself, after the press.
    assert.equal(await code.count(), 0, 'a code was asked for');
  };
  const type = async (letter) => {
    const sent = page.waitForResponse((answer) => /\/api\/term\/[^/]+\/in$/.test(answer.url()));
    await page.keyboard.type(letter);
    assert.equal((await sent).status(), 200);
  };
  try {
    await press();
    await type('a');
    await step('typed');
    await page.reload();
    await press();
    await type('b');
    await step('typed again');
    await page.keyboard.type('c');
    await page.locator('.xterm-helper-textarea').waitFor({ state: 'detached' });
    await page.getByLabel('Agent screen').getByText('reader ready').waitFor();
    await page.getByLabel('Agent screen').press('Enter');
    await code.waitFor();
    await step('locked');
    assert.deepEqual(errors, []);
    assert.deepEqual(await page.evaluate(() => window.blocked), []);
  } catch (error) {
    console.error(errors, (await page.locator('body').innerText().catch(() => '')).slice(0, 1500));
    throw error;
  }
}

// The page inside the Mac app, on the locked screen of the CTO lead. The app's prompt is made up here.
async function runInTheApp(browser) {
  const errors = [];
  const questions = [];
  let answer;
  const context = await browser.newContext({ viewport: { width: Number(width), height: 900 }, reducedMotion: 'reduce' });
  await context.exposeFunction('madeUpPrompt', (body) => {
    questions.push(body);
    return new Promise((done) => { answer = done; });
  });
  await context.addInitScript(() => {
    window.webkit = { messageHandlers: { askTyping: { postMessage: (body) => window.madeUpPrompt(body) } } };
  });
  const page = await openPage(context, errors);
  const opened = [];
  page.on('request', (request) => { if (/\/api\/term\/(open|ask)$/.test(request.url())) opened.push(request.url()); });
  const pane = page.getByRole('region', { name: 'Agent pane' });
  const button = page.getByRole('button', { name: 'Open with Touch ID or password' });
  const choose = async (role) => {
    await selectMapAgent(page, role);
  };
  const asked = async (count) => {
    const end = Date.now() + 15000;
    while (questions.length < count && Date.now() < end) await page.waitForTimeout(25);
    assert.equal(questions.length, count, 'the number of prompts');
  };
  try {
    await choose('lead');
    await button.waitFor();
    await pane.getByText('This lets you type into every agent in this app, until you turn typing off.').waitFor();
    const box = await page.locator('.bay-agent-screen-placeholder').boundingBox();
    assert.ok(box.height <= 150, `the locked screen is ${box.height} high`);
    await page.screenshot({ path: `${output}/locked-${width}.png` });

    await button.evaluate((node) => { node.click(); node.dispatchEvent(new MouseEvent('click', { bubbles: true })); });
    await page.waitForTimeout(500);
    await asked(0);

    await button.click();
    await asked(1);
    await page.screenshot({ path: `${output}/asking-${width}.png` });
    await page.locator('.bay-agent-screen-button:not([data-how])').click({ force: true });  // A second press while the prompt is open.
    await page.waitForTimeout(500);
    await asked(1);
    answer('cancelled');
    await pane.getByText('You cancelled, so this screen stays locked. Press again to open it.').waitFor();
    await page.screenshot({ path: `${output}/cancelled-${width}.png` });
    await button.press('Enter');
    await asked(2);
    answer('failed');
    await pane.getByText('This screen stays locked: typing was not turned on.').waitFor();
    // A page that says yes to itself gets nothing: the server knows of no right.
    await button.click();
    await asked(3);
    answer('on');
    await pane.getByText('This screen stays locked: typing was not turned on.').waitFor();
    assert.deepEqual(opened, []);

    await step('turn on elsewhere');  // In the settings: the page hears of it at its next look, and drops the line.
    await page.getByRole('button', { name: 'Open private screen' }).waitFor();
    assert.equal(await pane.getByText('This screen stays locked').count(), 0);
    await step('turn off elsewhere');
    await button.waitFor();

    // The person goes to another agent while the prompt is open.
    await button.click();
    await asked(4);
    await choose('editor');
    await page.getByLabel('Agent screen').waitFor();
    await step('moved on');
    answer('on');
    await page.waitForTimeout(1500);
    assert.deepEqual(opened, [], 'a screen opened that nobody pressed');
    assert.equal(await page.locator('.xterm-helper-textarea').count(), 0);
    await step('nothing opened');

    // A press on another agent while the prompt is open: no second prompt, and the last press gets the answer.
    await page.reload();
    await choose('editor');
    await pane.getByText('Click or press Return to open with Touch ID or password').waitFor();
    await page.getByLabel('Agent screen').press('Enter');
    await asked(5);
    await choose('lead');
    await button.click();
    await page.waitForTimeout(300);
    await asked(5);
    await step('prompt');
    // The prompt of macOS takes the window's focus, and the screen can be there before the window is back.
    await page.evaluate(() => {
      document.hasFocus = () => false;
      window.dispatchEvent(new Event('blur'));
    });
    answer('on');
    await page.locator('.bay-terminal-layout[data-state="live"]').waitFor();
    await page.waitForTimeout(300);
    assert.equal(await page.locator('.xterm-helper-textarea:focus').count(), 0, 'it took the keyboard without the window');
    await page.evaluate(() => {
      delete document.hasFocus;
      window.dispatchEvent(new Event('focus'));
    });
    await page.locator('.xterm-helper-textarea:focus').waitFor({ state: 'attached' });
    const sent = page.waitForResponse((reply) => /\/api\/term\/[^/]+\/in$/.test(reply.url()));
    await page.keyboard.type('a');
    assert.equal((await sent).status(), 200);
    await page.screenshot({ path: `${output}/opened-${width}.png` });
    await step('typed');
    assert.deepEqual(questions, [null, null, null, null, null], 'the page said more than its question');
    assert.deepEqual(opened.map((url) => url.split('/').pop()), ['open'], 'a code was asked for');
    assert.deepEqual(errors, []);
    assert.deepEqual(await page.evaluate(() => window.blocked), []);
  } catch (error) {
    console.error(errors, questions, opened, (await page.locator('body').innerText().catch(() => '')).slice(0, 1500));
    throw error;
  }
}

// The page inside the Mac app, on one agent's terminal. The test is the app: it signs the page's request.
async function runWithATouch(browser) {
  const errors = [];
  const questions = [];
  const typed = [];
  let answer;
  const context = await browser.newContext({ viewport: { width: Number(width), height: 900 }, reducedMotion: 'reduce' });
  await context.exposeFunction('madeUpTouch', (body) => {
    if (body === 'state') return { state: 'ready' };
    questions.push(body);
    return new Promise((done) => { answer = done; });
  });
  await context.addInitScript(() => {
    window.webkit = { messageHandlers: { askTerminal: { postMessage: (body) => window.madeUpTouch(body) } } };
  });
  const page = await openPage(context, errors);
  page.on('request', (request) => { if (/\/api\/term\/[^/]+\/in$/.test(request.url())) typed.push(request.url()); });
  const pane = page.getByRole('region', { name: 'Agent pane' });
  const read = page.getByRole('button', { name: 'Only read' });
  const type = page.getByRole('button', { name: 'Read and type' });
  const live = page.locator('.bay-terminal-layout[data-state="live"]');
  const choose = async (role) => {
    await selectMapAgent(page, role);
  };
  const asked = async (count) => {
    const end = Date.now() + 15000;
    while (questions.length < count && Date.now() < end) await page.waitForTimeout(25);
    assert.equal(questions.length, count, 'the number of prompts');
  };
  const touchFor = async (count) => {
    await asked(count);
    await step('touch ' + JSON.stringify(questions.at(-1)));
    answer({ state: 'open', text: '' });
    await live.waitFor();
  };
  try {
    await choose('reader');
    await read.waitFor();
    await pane.getByText('One touch opens only this terminal.').waitFor();
    await page.screenshot({ path: `${output}/touch-closed-${width}.png` });
    await read.evaluate((node) => node.click());  // A script's click is no press.
    await page.waitForTimeout(500);
    await asked(0);

    await read.click();
    await asked(1);
    answer({ state: 'cancelled' });
    await page.getByText('You cancelled, so this terminal stays closed.').first().waitFor();

    // A page that says yes to itself gets nothing: the server knows of no touch.
    await type.click();
    await asked(2);
    answer({ state: 'open', text: '' });
    await type.waitFor();
    await page.waitForTimeout(500);
    assert.equal(await live.count(), 0, 'a terminal opened with no touch');

    await read.click();
    await touchFor(3);
    await page.getByText('You can only read this terminal. Typing needs a touch of its own.').waitFor();
    await page.locator('.bay-terminal-layout .xterm').click();
    await page.keyboard.type('no');
    await page.waitForTimeout(500);
    assert.deepEqual(typed, [], 'a key left a page that may only read');
    await page.screenshot({ path: `${output}/touch-read-${width}.png` });
    await step('reading');

    await page.getByRole('button', { name: 'Type with Touch ID' }).click();
    await touchFor(4);
    await page.locator('.xterm-helper-textarea:focus').waitFor({ state: 'attached' });
    const sent = page.waitForResponse((reply) => /\/api\/term\/[^/]+\/in$/.test(reply.url()));
    await page.keyboard.type('a');
    assert.equal((await sent).status(), 200);
    await page.screenshot({ path: `${output}/touch-type-${width}.png` });
    await step('typed');

    await choose('editor');  // Who leaves the terminal ends its right.
    await live.waitFor({ state: 'detached' }).catch(() => live.waitFor({ state: 'hidden' }));
    await step('left');
    await choose('reader');
    await type.waitFor();
    await asked(4);

    // A terminal that broke asks for a new touch, never for the switch that types into every agent.
    await type.click();
    await touchFor(5);
    await page.locator('.xterm-helper-textarea:focus').waitFor({ state: 'attached' });
    await page.route(/\/api\/term\/[^/]+\/in$/, (route) => route.fulfill({ status: 500, json: { error: 'tmux', message: 'It broke.' } }));
    await page.keyboard.type('b');
    await type.waitFor();
    assert.equal(await page.getByRole('button', { name: 'Reconnect' }).isVisible(), false);
    await step('broke');
    assert.equal(new Set(questions.map((question) => question.ticket)).size, 5, 'a ticket was used twice');
    assert.deepEqual(errors, []);
    assert.deepEqual(await page.evaluate(() => window.blocked), []);
  } catch (error) {
    console.error(errors, questions, (await page.locator('body').innerText().catch(() => '')).slice(0, 1500));
    throw error;
  }
}

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'] });
  try {
    await ({ switch: runWithTheSwitch, app: runInTheApp, touch: runWithATouch }[scenario] ?? run)(browser);
  } finally {
    await browser.close();
  }
})().then(() => process.exit(0), (error) => { console.error(error); process.exit(1); });
