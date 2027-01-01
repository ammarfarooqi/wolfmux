// The real page against the real server, for tests/map-term.sh, which plays the human and the agent.
// It says a word on stdout when a step is ready and goes on when a line comes back on stdin.
// Run: node term-page.cjs ORIGIN KEY WIDTH SCREENSHOT_DIR [switch|app|app-with-key]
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

// The Mac app has a Touch ID key, and the browser can ask only for app-wide typing.
async function runInTheAppWithKey(browser) {
  const errors = [];
  const questions = [];
  const perAgentQuestions = [];
  const terminalRequests = [];
  let keyChecks = 0;
  let answer;
  const context = await browser.newContext({ viewport: { width: Number(width), height: 900 }, reducedMotion: 'reduce' });
  await context.exposeFunction('madeUpPrompt', (body) => {
    questions.push(body);
    return new Promise((done) => { answer = done; });
  });
  await context.exposeFunction('madeUpTouch', (body) => {
    if (body === 'state') {
      keyChecks += 1;
      return { state: 'ready' };
    }
    perAgentQuestions.push(body);
    return { state: 'cancelled' };
  });
  await context.addInitScript(() => {
    window.webkit = { messageHandlers: {
      askTyping: { postMessage: (body) => window.madeUpPrompt(body) },
      askTerminal: { postMessage: (body) => window.madeUpTouch(body) },
    } };
  });
  const page = await openPage(context, errors);
  page.on('request', (request) => {
    if (/\/api\/term\/(open|ask)$/.test(request.url())) terminalRequests.push(request.url().split('/').pop());
  });
  const pane = page.getByRole('region', { name: 'Agent pane' });
  const live = page.locator('.bay-terminal-layout[data-state="live"]');
  const press = async (role) => {
    await selectMapAgent(page, role);
    const picture = pane.getByLabel('Agent screen');
    await picture.getByText(`${role} ready`).waitFor();
    await picture.click();
  };
  const asked = async (count) => {
    const end = Date.now() + 15000;
    while (questions.length < count && Date.now() < end) await page.waitForTimeout(25);
    assert.equal(questions.length, count, 'the number of prompts');
  };
  const ready = (role) => live.locator('.xterm-rows').getByText(`${role} ready`).waitFor();
  try {
    await selectMapAgent(page, 'reader');
    await pane.getByText('This lets you type into every agent in this app, until you turn typing off.').waitFor();
    const end = Date.now() + 15000;
    while (!keyChecks && Date.now() < end) await page.waitForTimeout(25);
    assert.ok(keyChecks > 0, 'the app did not report the installed key');
    assert.equal(await pane.getByRole('button', { name: 'Only read' }).count(), 0);
    assert.equal(await pane.getByRole('button', { name: 'Read and type' }).count(), 0);

    await press('reader');
    await asked(1);
    answer('cancelled');
    await pane.getByText('You cancelled, so this screen stays locked. Press again to open it.').waitFor();
    assert.deepEqual(terminalRequests, []);
    assert.equal(await live.count(), 0);
    await step('cancelled without opening');

    await press('writer');
    await asked(2);
    await step('approve app typing');
    answer('on');
    await ready('writer');
    await press('reader');
    await ready('reader');
    await asked(2);

    // A fresh page with the switch already on opens both agents without asking.
    await page.reload();
    const turnOff = page.getByRole('button', { name: 'Turn typing off' });
    await turnOff.waitFor();
    await press('writer');
    await ready('writer');
    await press('reader');
    await ready('reader');
    await asked(2);

    const switchedOff = page.waitForResponse((response) => response.url().endsWith('/api/term/off'));
    await turnOff.click();
    assert.equal((await switchedOff).status(), 200);
    await live.waitFor({ state: 'hidden' });
    await step('typing turned off');
    await press('writer');
    await asked(3);
    answer('cancelled');
    await pane.getByText('You cancelled, so this screen stays locked. Press again to open it.').waitFor();
    assert.equal(await live.count(), 0);
    assert.deepEqual(questions, [null, null, null]);
    assert.deepEqual(perAgentQuestions, []);
    assert.deepEqual(terminalRequests, ['open', 'open', 'open', 'open']);
    assert.deepEqual(errors, []);
    assert.deepEqual(await page.evaluate(() => window.blocked), []);
  } catch (error) {
    console.error(errors, questions, perAgentQuestions, (await page.locator('body').innerText().catch(() => '')).slice(0, 1500));
    throw error;
  }
}

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'] });
  try {
    await ({ switch: runWithTheSwitch, app: runInTheApp, 'app-with-key': runInTheAppWithKey }[scenario] ?? run)(browser);
  } finally {
    await browser.close();
  }
})().then(() => process.exit(0), (error) => { console.error(error); process.exit(1); });
