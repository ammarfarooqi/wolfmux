const assert = require('node:assert/strict');
const { chromium } = require('playwright');

const url = process.argv[2];

async function check() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage();
    page.setDefaultTimeout(7000);
    await page.route(url + '/chat-review', (route) => route.fulfill({
      contentType: 'text/html',
      body: '<link rel="stylesheet" href="/assets/ui/chat.css"><div class="bay-scroll"></div>',
    }));
    await page.goto(url + '/chat-review');
    await page.evaluate(async () => {
      const { createChat } = await import('/assets/ui/chat.mjs');
      const clock = '2026-12-29T15:00:00Z';
      const reader = { id: 'private/default/reader', role: 'reader', isLead: false };
      const writer = { id: 'private/default/writer', role: 'writer', isLead: false };
      const fixture = window.review = {
        messages: new Map([
          [reader.id, Array.from({ length: 25 }, (_, i) => ({
            id: 'm' + (i + 100), direction: i === 24 ? 'out' : 'in', text: 'History ' + i, at: clock,
          }))],
          [writer.id, [{ id: 'm200', direction: 'in', text: 'Writer history', at: clock }]],
        ]),
        mode: 'unknown', sends: [], reads: 0, holds: 0, pending: null, pageKeys: [],
        add(id, direction, text, agent = reader.id) {
          this.messages.get(agent).push({ id, direction, text, at: clock });
        },
      };
      document.addEventListener('keydown', (event) => fixture.pageKeys.push(event.key));
      const chat = createChat(async (agent, cursor, signal) => {
        fixture.reads++;
        if (fixture.mode === 'unknown') {
          throw Object.assign(new Error('unknown error'), { status: 503, why: 'toString' });
        }
        if (fixture.mode === 'fail') {
          throw Object.assign(new Error('store busy'), { status: 503, why: 'store' });
        }
        if (fixture.mode === 'forbidden') throw Object.assign(new Error('key lost'), { status: 403 });
        if (fixture.mode === 'hold') {
          fixture.holds++;
          await new Promise((resolve, reject) => {
            fixture.pending = resolve;
            signal.addEventListener('abort', () => reject(signal.reason), { once: true });
          });
        }
        return {
          messages: fixture.messages.get(agent).filter((message) =>
            !cursor.after || Number(message.id.slice(1)) > Number(cursor.after.slice(1))),
          more: false,
          sent: (({ id } = {}) => id ? { id, read: fixture.read ?? null } : null)(
            fixture.messages.get(agent).filter((message) => message.direction === 'out').at(-1)),
        };
      }, async (message) => {
        fixture.sends.push(message);
        const id = 'm' + (128 + fixture.sends.length);
        if (fixture.holdSend) await new Promise((resolve) => { fixture.finishSend = resolve; });
        fixture.add(id, 'out', message.text, message.agent);
        return { status: 'stored', id, copy: 'm201' };
      });
      const body = document.querySelector('.bay-scroll');
      const intro = document.createElement('div');
      intro.style.height = '550px';
      body.style.cssText = 'height: 280px; overflow-y: auto';
      const notes = document.createElement('details');
      const summary = document.createElement('summary');
      summary.textContent = 'Send a note';
      notes.open = true;
      notes.append(summary, chat.section);
      body.append(intro, notes);
      let receiver = reader;
      fixture.setActive = (active) => chat.follow(receiver, active);
      notes.addEventListener('toggle', () => fixture.setActive(notes.open));
      fixture.select = (role) => {
        receiver = role === 'writer' ? writer : reader;
        fixture.setActive(true);
      };
      fixture.removeIntro = () => {
        intro.remove();
        body.removeAttribute('style');
      };
      fixture.setActive(true);
    });
    const chat = page.getByRole('region', { name: 'Agent chat' });
    const field = chat.getByRole('textbox', { name: 'Message', exact: true });
    const scroller = chat.locator('.bay-chat-scroll');
    const waiting = chat.locator('.bay-chat-state');
    const stale = chat.getByText('Chat may be out of date.', { exact: true });
    const summary = page.getByText('Send a note', { exact: true });
    const toggleNotes = async () => {
      await summary.click();
      await chat.waitFor({ state: 'hidden' });
      await summary.click();
      await chat.waitFor({ state: 'visible' });
    };
    const atBottom = () => page.waitForFunction(() => {
      const node = document.querySelector('.bay-chat-scroll');
      return node.clientHeight > 0 && node.scrollHeight - node.clientHeight - node.scrollTop < 2;
    });
    const setScroll = (top) => scroller.evaluate((node, target) => {
      node.scrollTop = target === null ? node.scrollHeight : target;
      node.dispatchEvent(new Event('scroll'));
      return node.scrollTop;
    }, top);

    await chat.getByText('The message store could not be read.', { exact: true }).waitFor();
    const firstFailure = await page.evaluate(() => {
      const drawer = document.querySelector('.bay-scroll');
      const revealed = drawer.scrollTop;
      drawer.scrollTop = 0;
      return { reads: window.review.reads, revealed };
    });
    assert.ok(firstFailure.revealed > 0, 'the first error should reveal the composer');
    await page.waitForFunction((previous) => window.review.reads >= previous + 2, firstFailure.reads);
    assert.equal(await page.locator('.bay-scroll').evaluate((node) => node.scrollTop), 0,
      'repeated failures must keep the reader’s scroll position');
    await page.evaluate(() => {
      window.review.removeIntro();
      window.review.mode = 'normal';
    });
    await waiting.waitFor();
    await atBottom();
    const oldTop = await setScroll(180);
    assert.ok(oldTop > 0);
    await toggleNotes();
    await page.waitForFunction((top) => document.querySelector('.bay-chat-scroll').scrollTop === top, oldTop);
    await page.evaluate(() => window.review.add('m125', 'in', 'An update while reading older messages'));
    await chat.getByText('An update while reading older messages').waitFor();
    assert.equal(await scroller.evaluate((node) => node.scrollTop), oldTop);
    await setScroll(null);
    await toggleNotes();
    await atBottom();
    await page.evaluate(() => window.review.add('m126', 'out', 'Another outgoing message'));
    await chat.getByText('Another outgoing message').waitFor();
    await atBottom();

    // The state stands under the newest sent message and follows the record.
    const newestSent = chat.locator('[data-direction=out]').filter({ hasText: 'Another outgoing message' });
    assert.equal(await waiting.count(), 1);
    assert.equal(await newestSent.locator('.bay-chat-state').textContent(), 'Sent');
    await page.evaluate(() => { window.review.read = '2026-12-29T15:01:00Z'; });
    await newestSent.getByText(/^Read by reader · /).waitFor();
    await page.evaluate(() => { window.review.read = null; });

    // An answer that he cannot see is announced, and never moves what he reads.
    const drawer = page.locator('.bay-scroll');
    const news = page.getByRole('button', { name: 'New answer from reader', exact: true });
    assert.equal(await news.count(), 0);
    const readingTop = await setScroll(60);
    // The message field is just out of view, but he reads older messages: the drawer stays too.
    await page.evaluate(() => { document.querySelector('.bay-scroll').style.cssText = 'height: 200px; overflow-y: auto'; });
    await drawer.evaluate((node) => {
      const list = document.querySelector('.bay-chat-scroll').getBoundingClientRect();
      node.scrollTop += list.bottom - node.getBoundingClientRect().bottom + 4;
    });
    await page.waitForTimeout(100);
    const drawerTop = await drawer.evaluate((node) => node.scrollTop);
    await page.evaluate(() => window.review.add('m127', 'in', 'Answer below the list'));
    await news.waitFor();
    assert.equal(await drawer.evaluate((node) => node.scrollTop), drawerTop);
    assert.equal(await scroller.evaluate((node) => node.scrollTop), readingTop);
    await news.click();
    await news.waitFor({ state: 'detached' });
    await atBottom();
    await page.evaluate(() => {
      const box = document.querySelector('.bay-scroll');
      box.style.cssText = 'height: 150px; overflow-y: auto';
      const record = document.createElement('div');
      record.id = 'record';
      record.style.height = '900px';
      box.append(record);
    });
    await drawer.evaluate((node) => { node.scrollTop = node.scrollHeight; });
    await page.waitForTimeout(100);
    const recordTop = await drawer.evaluate((node) => node.scrollTop);
    await page.evaluate(() => window.review.add('m128', 'in', 'Answer above the record'));
    await news.waitFor();
    assert.ok(Math.abs(await drawer.evaluate((node) => node.scrollTop) - recordTop) < 2);
    await news.click();
    await news.waitFor({ state: 'detached' });
    assert.equal(await scroller.evaluate((node) => {
      const bottom = document.querySelector('.bay-scroll').getBoundingClientRect().bottom;
      return node.getBoundingClientRect().bottom <= bottom + 1;
    }), true);
    await page.evaluate(() => {
      document.getElementById('record').remove();
      document.querySelector('.bay-scroll').removeAttribute('style');
    });

    await field.fill('Draft remains editable');
    await page.evaluate(() => { window.review.mode = 'fail'; });
    await stale.waitFor();
    assert.ok(await waiting.isVisible());
    assert.ok(await chat.getByText('Another outgoing message').isVisible());
    assert.equal(await field.evaluate((node) => document.activeElement === node && !node.disabled), true);
    await page.keyboard.press('x');
    assert.equal(await field.inputValue(), 'Draft remains editablex');
    assert.equal(await page.evaluate(() => window.review.pageKeys.includes('x')), false);

    await page.evaluate(() => {
      window.review.mode = 'hold';
      window.review.setActive(false);
      window.review.setActive(true);
    });
    await page.waitForFunction(() => window.review.holds === 1);
    assert.equal(await field.isEnabled(), true);
    assert.equal(await field.inputValue(), 'Draft remains editablex');
    await toggleNotes();
    await page.waitForFunction(() => window.review.holds === 2);
    assert.equal(await field.isEnabled(), true);
    assert.equal(await field.inputValue(), 'Draft remains editablex');
    await field.fill('');
    await field.press('Enter');
    const validation = chat.getByText('Write a message first.', { exact: true });
    await validation.waitFor();
    await field.fill('function f() {\n\treturn 42;\n}');
    await validation.waitFor({ state: 'hidden' });
    await waiting.waitFor();
    await field.press('Enter');
    const sent = chat.locator('[data-direction=out]').filter({ hasText: 'return 42;' });
    await sent.waitFor();
    assert.equal(await sent.locator('.bay-chat-stamp').textContent(), 'Map');
    assert.equal(await page.evaluate(() => window.review.sends[0].text), 'function f() {\n    return 42;\n}');
    await page.evaluate(() => {
      window.review.mode = 'normal';
      window.review.pending?.();
    });
    await stale.waitFor({ state: 'hidden' });
    await sent.getByText(/^Map · /).waitFor();
    assert.equal(await sent.count(), 1);

    const select = (role) => page.evaluate((name) => window.review.select(name), role);
    await field.fill('Draft for reader');
    // A tall message field stays tall for the next agent. Its newest message is in view on opening all the same.
    const newestInView = (text) => page.waitForFunction((words) => {
      const row = [...document.querySelectorAll('.bay-chat-bubble')].find((node) => node.textContent === words);
      if (!row) return false;
      const { top, bottom } = row.getBoundingClientRect();
      return ['.bay-scroll', '.bay-chat-scroll'].every((name) => {
        const box = document.querySelector(name).getBoundingClientRect();
        return top >= box.top - 1 && bottom <= box.bottom + 1;
      });
    }, text);
    await page.evaluate(() => {
      const box = document.querySelector('.bay-scroll');
      box.style.cssText = 'height: 440px; overflow-y: auto';
      box.querySelector('textarea').style.height = '420px';
      box.scrollTop = 0;
    });
    await select('writer');
    await newestInView('Writer history');
    await page.waitForTimeout(150);
    await newestInView('Writer history');
    assert.equal(await field.inputValue(), '');
    await select('reader');
    assert.equal(await field.inputValue(), 'Draft for reader');
    await select('writer');
    await page.evaluate(() => {
      const box = document.querySelector('.bay-scroll');
      box.removeAttribute('style');
      box.querySelector('textarea').removeAttribute('style');
    });
    await field.fill('Draft for writer');
    await select('reader');
    assert.equal(await field.inputValue(), 'Draft for reader');
    await select('writer');
    assert.equal(await field.inputValue(), 'Draft for writer');
    await select('reader');
    await page.evaluate(() => { window.review.holdSend = true; });
    await field.press('Enter');
    await page.waitForFunction(() => typeof window.review.finishSend === 'function');
    await select('writer');
    assert.equal(await field.inputValue(), 'Draft for writer');
    await page.evaluate(() => window.review.finishSend());
    await page.waitForFunction(() => window.review.messages.get('private/default/reader')
      .some((message) => message.text === 'Draft for reader'));
    assert.equal(await field.inputValue(), 'Draft for writer');
    assert.equal(await chat.getByText('Draft for reader', { exact: true }).count(), 0);
    assert.equal(await page.evaluate(() => window.review.sends.at(-1).agent), 'private/default/reader');
    await select('reader');
    await chat.getByText('Draft for reader', { exact: true }).waitFor();
    assert.equal(await field.inputValue(), '');

    await atBottom();
    const noteOnlyBelow = await drawer.evaluate((node) => {
      node.style.cssText = 'overflow-y: auto; overflow-anchor: none';
      node.scrollTop = 0;
      const note = node.querySelector('.bay-chat-note');
      const field = node.querySelector('.bay-chat-entry');
      // Model a small layout shift that leaves the field inside and clips only the note.
      node.style.height = Math.ceil(note.getBoundingClientRect().bottom - node.getBoundingClientRect().top - 5) + 'px';
      const bottom = node.getBoundingClientRect().bottom;
      window.review.add('m899', 'in', 'Answer with the note below the drawer');
      return field.getBoundingClientRect().bottom <= bottom && note.getBoundingClientRect().bottom > bottom + 1;
    });
    assert.equal(noteOnlyBelow, true, 'the fixture must clip only the identity note');
    await chat.getByText('Answer with the note below the drawer', { exact: true }).waitFor();
    assert.equal(await field.evaluate((node) => {
      const note = document.getElementById(node.getAttribute('aria-describedby'));
      const bottom = node.closest('.bay-scroll').getBoundingClientRect().bottom;
      return Math.max(node.getBoundingClientRect().bottom, note.getBoundingClientRect().bottom) <= bottom + 1;
    }), true, 'a new reply keeps the field and its identity note in view');
    await drawer.evaluate((node) => node.removeAttribute('style'));

    await field.fill('Draft stays through an explicit refusal');
    await setScroll(60);
    await page.evaluate(() => window.review.add('m900', 'in', 'Answer before the refusal'));
    await news.waitFor();
    await page.evaluate(() => { window.review.mode = 'forbidden'; });
    await chat.getByText('This page no longer has access to chat.').waitFor();
    assert.equal(await news.count(), 0);
    assert.equal(await field.isEnabled(), false);
    assert.equal(await field.inputValue(), 'Draft stays through an explicit refusal');
    await chat.getByText('Another outgoing message').waitFor({ state: 'hidden' });
    const stoppedAt = await page.evaluate(() => window.review.reads);
    await new Promise((resolve) => setTimeout(resolve, 2200));
    assert.equal(await page.evaluate(() => window.review.reads), stoppedAt);
  } finally {
    await browser.close();
  }
}

check().catch((error) => { console.error(error); process.exitCode = 1; });
