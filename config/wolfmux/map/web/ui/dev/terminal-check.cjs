// Run with Node and Playwright: node terminal-check.cjs WEB_ROOT SCREENSHOT_DIR
// TERMINAL_ENGINE=webkit runs the strict-CSP and terminal checks on WebKit.
// TERMINAL_WIDTH_ONLY=102, 220, or both runs the shared-width checks alone.
const assert = require('node:assert/strict');
const { readFile, mkdir, mkdtemp, rm, writeFile } = require('node:fs/promises');
const { createServer } = require('node:http');
const { once } = require('node:events');
const { extname, join, resolve, sep } = require('node:path');
const { chromium, webkit } = require('playwright');

const web = resolve(process.argv[2]);
const output = resolve(process.argv[3]);
const engine = process.env.TERMINAL_ENGINE ?? 'chromium';
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript',
  '.mjs': 'text/javascript', '.svg': 'image/svg+xml' };
const csp = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; " +
  "font-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";
const now = new Date().toISOString();
const project = 'shoal';
const team = 'chart';
const agent = { id: project + '/' + team + '/reader', role: 'reader', kind: 'worker', state: 'running',
  model: 'Sonnet', tasks: [], context_percent: 12, wrote_at: now };
const privateLead = { ...agent, id: project + '/' + team + '/lead', role: 'lead', kind: 'lead' };
const privateWords = 'Fixture private memory 947';
const snapshot = { at: now, served_at: now, stale_seconds: 0, trouble: [], recent_events: [], problems: [],
  projects: [{ id: project, teams: [{ id: project + '/' + team, name: team, state: 'running',
    counts: { open: 0, in_progress: 0, blocked: 0, review: 0, done_today: 0 }, agents: [agent] }] }] };

function frame(type, value) {
  const payload = Buffer.from(typeof value === 'string' ? value : JSON.stringify(value));
  const header = Buffer.alloc(5);
  header[0] = type;
  header.writeUInt32BE(payload.length, 1);
  return Buffer.concat([header, payload]);
}

async function mockTerminal({ privateFixture = false, longPicture = false, standingFixture = false,
  initialCols = 99, initialRows = 4, initialOutput, sample = snapshot } = {}) {
  const calls = [];
  const frames = [];
  let approved = false;
  let granted = false;
  let secretIssued = false;
  let sessions = 0;
  let openedRole;
  let stream;
  let lastSeq = 0;
  let shared = true;
  let size = { cols: initialCols, rows: initialRows };
  let screenStatus = 200;
  let screenReads = 0;
  let standing = standingFixture;
  let screenLocked = false;
  let refuseInput = false;
  let refuseOpen = false;
  let sessionOpen = false;
  const until = Math.floor(Date.now() / 1000) + 180;

  function send(type, value) {
    frames.push([type, value, Boolean(stream)]);
    stream?.write(frame(type, value));
  }

  const server = createServer(async (req, res) => {
    res.setHeader('Content-Security-Policy', csp);
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    function json(value, status = 200) {
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(JSON.stringify(value));
    }
    const url = new URL(req.url, 'http://127.0.0.1');
    const path = url.pathname;
    if (path.startsWith('/api/') && req.headers['x-wolfmux-map-key'] !== 'terminal-fixture') {
      json({ error: 'key', text: 'Wrong map key.' }, 403);
    } else if (path === '/api/snapshot') {
      if (!privateFixture) json(sample);
      else json({ ...snapshot, projects: [{ id: project, teams: [
        { ...snapshot.projects[0].teams[0], agents: [agent, privateLead] },
      ] }] });
    } else if (path === '/api/events') {
      json({ cursor: '0', events: [] });
    } else if (path === '/api/coming') {
      json({ updated: null, items: [] });
    } else if (path === '/api/agent') {
      json({}, 404);
    } else if (path === '/api/chat') {
      json({ messages: [], more: false });
    } else if (path === '/api/asks') {
      json(sample.human_requests ?? { asks: [], more: false, unread: [], count: 0 });
    } else if (path === '/api/live') {
      screenReads += 1;
      const id = url.searchParams.get('agent');
      if (privateFixture && id === privateLead.id) json({ why: 'private' }, 403);
      else {
        const lines = longPicture ? Array.from({ length: 40 }, (_, i) => 'Read-only fixture line ' + i)
          : ['Read-only fixture pane'];
        const picture = { agent: id, at: snapshot.at, lines };
        json(screenStatus === 200 ? picture : {}, screenStatus);
      }
    } else if (path.startsWith('/api/term/')) {
      let body = null;
      if (req.method === 'POST') {
        let data = '';
        try {
          for await (const chunk of req) data += chunk;
        } catch (error) {
          if (error.code === 'ECONNRESET') return;
          throw error;
        }
        body = JSON.parse(data);
      }
      const route = path.slice('/api/term'.length);
      calls.push({ route, body });
      if (route === '/ask') {
        json({ state: 'asked', code: 'DEMO-1234', ticket: 'fixture-ticket',
          command: 'teamctl map terminal-confirm', expires: Date.now() / 1000 + 90 });
      } else if (route === '/state') {
        const extra = { ...(privateFixture ? { private_agent: privateLead.id } : {}),
          ...(standing ? { standing: true } : {}) };
        if (req.headers['x-map-ticket'] !== 'fixture-ticket') {
          json({ state: 'none', open_until: granted && !standing ? until : null, ...extra });
        } else if (!approved) json({ state: 'asked', open_until: null, ...extra });
        else if (!secretIssued) {
          secretIssued = true;
          granted = true;
          json({ state: 'open', secret: 'fixture-secret', until, open_until: until, ...extra });
        } else json({ state: 'none', open_until: granted ? until : null, ...extra });
      } else if (route === '/session' && standing) {
        granted = true;
        json({ state: 'open', until: null, standing: true, secret: 'fixture-secret' });
      } else if (route === '/close' || route === '/off') {
        sessionOpen = false;
        if (route === '/off') standing = granted = false;
        send(3, { reason: route === '/off' ? 'locked' : 'closed', text: 'The terminal ended.' });
        stream?.end();
        json({ ok: true });
      } else if (route === '/lock') {
        assert.equal(req.headers['x-map-term'], undefined);
        granted = false;
        send(3, { reason: 'locked', text: 'Terminal access locked.' });
        stream?.end();
        json({ ok: true });
      } else if (!granted || req.headers['x-map-term'] !== 'fixture-secret') {
        json({ error: 'grant', text: 'Terminal access ended.' }, 403);
      } else if (route === '/open') {
        if (screenLocked || refuseOpen) {
          refuseOpen = false;
          return json({ error: 'person', text: 'Click the screen and type again.' }, 403);
        }
        assert.ok(body.role === agent.role || (privateFixture && body.role === privateLead.role));
        assert.deepEqual(body, { project, team, role: body.role, cols: body.cols, rows: body.rows });
        openedRole = body.role;
        sessionOpen = true;
        lastSeq = 0;
        sessions += 1;
        if (!shared) size = { cols: body.cols, rows: body.rows };
        json({ id: 'fixture-' + sessions, ...size, shared });
      } else if (route.endsWith('/out')) {
        if (screenLocked) return json({ error: 'person', text: 'Click the screen and type again.' }, 403);
        if (standing && !sessionOpen) return json({ error: 'not_found', text: 'There is no such terminal.' }, 404);
        // The native Map server writes a close-delimited HTTP stream.
        res.useChunkedEncodingByDefault = false;
        res.writeHead(200, { 'content-type': 'application/octet-stream', connection: 'close' });
        stream = res;
        res.on('close', () => { if (stream === res) stream = null; });
        const start = frame(2, { ...size, shared, reset: true });
        res.write(start.subarray(0, 3));
        setTimeout(() => {
          if (stream !== res) return;
          res.write(start.subarray(3));
          send(1, openedRole === privateLead.role ? privateWords :
            initialOutput ?? '\x1b[32mFixture pane ready\x1b[0m\r\n$ ');
        }, 20);
      } else if (route.endsWith('/in')) {
        assert.equal(body.seq, lastSeq + 1);
        if (screenLocked || refuseInput) {
          refuseInput = false;
          return json({ error: 'person', text: 'Click the screen and type again.' }, 403);
        }
        lastSeq = body.seq;
        const bytes = Buffer.from(body.data, 'base64').toString();
        if (bytes === '\x1b[B') {
          json({ error: 'no_input', text: 'Only the first part was typed. Look at the pane before you go on.',
            typed: 1, expected: lastSeq + 1 }, 409);
          return;
        }
        if (bytes === 'a') send(1, 'answer from the fixture');
        json({ ok: true });
      } else if (route.endsWith('/resize')) {
        if (!shared) {
          size = { cols: body.cols, rows: body.rows };
          send(2, { ...size, shared, reset: false });
        }
        json({ ok: true });
      } else if (route.endsWith('/focus') || route.endsWith('/close')) {
        json({ ok: true });
      } else {
        json({ error: 'test-route' }, 404);
      }
    } else {
      const file = resolve(web, path === '/' ? 'index.html' : path.replace(/^\/assets\//, ''));
      const type = mime[extname(file)];
      if (!file.startsWith(web + sep) || !type) { res.writeHead(404).end(); return; }
      try {
        const bytes = await readFile(file);
        res.writeHead(200, { 'content-type': type }).end(bytes);
      } catch {
        res.writeHead(404).end();
      }
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return {
    origin: 'http://127.0.0.1:' + server.address().port,
    calls,
    frames,
    approve() { approved = true; },
    send,
    resize(cols, rows = size.rows) {
      size = { cols, rows };
      send(2, { ...size, shared, reset: true });
    },
    unshare() { shared = false; send(2, { ...size, shared, reset: false }); },
    failScreen() { screenStatus = 500; },
    refuseNextInput() { refuseInput = true; },
    refuseNextOpen() { refuseOpen = true; },
    revokeSecret() { granted = false; },
    lockScreen() {
      screenLocked = true;
      if (standing && openedRole === 'lead') sessionOpen = false;  // The server ends a CTO lead's terminal here.
      stream?.destroy();
    },
    unlockScreen() { screenLocked = false; },
    idle() {
      sessionOpen = false;
      send(3, { reason: 'idle', text: 'The terminal was idle.' });
      stream?.end();
    },
    get screenReads() { return screenReads; },
    end() {
      send(3, { reason: 'pane_gone', text: 'The pane ended.' });
      stream?.end();
    },
    close() { server.closeAllConnections(); return new Promise((res) => server.close(res)); },
  };
}

async function waitFor(predicate, message) {
  for (let attempt = 0; attempt < 120; attempt += 1) {
    if (await predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  assert.fail(message);
}

function terminalShowsLastRow(page) {
  return page.waitForFunction(() => {
    const viewport = document.querySelector('.bay-terminal-viewport');
    const area = viewport?.closest('.bay-scroll, dialog');
    const lastRow = viewport?.querySelector('.xterm-rows > :last-child');
    if (!area || !lastRow) return false;
    const row = lastRow.getBoundingClientRect();
    const terminalsBottom = viewport.getBoundingClientRect().bottom;
    const visibleBottom = Math.min(area.getBoundingClientRect().bottom, terminalsBottom);
    return row.height > 0 && row.bottom <= visibleBottom + 1;
  });
}

async function check(browser, width) {
  const api = await mockTerminal();
  const context = await browser.newContext({
    viewport: { width, height: width === 390 ? 844 : 900 },
    ...(engine === 'chromium' && { permissions: ['clipboard-read', 'clipboard-write'] }),
  });
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  const errors = [];
  page.on('pageerror', (err) => errors.push(err.message));
  const assets = new Set();
  page.on('request', (request) => assets.add(new URL(request.url()).pathname));
  await page.addInitScript(() => {
    window.terminalCSP = [];
    window.terminalStyleErrors = 0;
    window.addEventListener('mapterminalstyleerror', () => { window.terminalStyleErrors += 1; });
    window.terminalPhase = 'opening map';
    window.addEventListener('securitypolicyviolation', (event) => window.terminalCSP.push({
      directive: event.violatedDirective, blocked: event.blockedURI, source: event.sourceFile,
      line: event.lineNumber, phase: window.terminalPhase,
    }));
  });
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('reader');
    await directory.getByRole('button', { name: /^reader / }).click();
    assert.equal([...assets].some((path) => path.includes('/vendor/xterm/')), false);

    await page.evaluate(() => { window.terminalPhase = 'opening terminal'; });
    const readOnlyScreen = page.getByLabel('Agent screen');
    await readOnlyScreen.waitFor();
    assert.equal(await readOnlyScreen.innerText(), 'Read-only fixture pane');
    assert.equal(api.calls.some(({ route }) => route === '/ask' || route === '/open'), false);
    await readOnlyScreen.press('Enter');
    await page.getByText('DEMO-1234', { exact: true }).waitFor();
    assert.doesNotMatch(await page.getByRole('group', { name: 'Terminal controls' }).innerText(), /proves|human/i);
    assert.equal(api.calls.some(({ route }) => route === '/open'), false);
    api.approve();
    const prompt = page.locator('.xterm-rows').getByText('Fixture pane ready');
    await prompt.waitFor();
    await terminalShowsLastRow(page);
    await page.getByText(/Map terminals are open until \d{2}:\d{2}/).waitFor();
    assert.equal(await page.locator('.xterm-rows').evaluate((rows) => rows.children.length), 4);
    await page.getByText('Also open in your own terminal: both show the same view.', { exact: true }).waitFor();
    const input = page.getByRole('textbox', { name: 'Agent terminal' });
    await input.focus();
    await page.keyboard.press('a');
    await page.locator('.xterm-rows').getByText(/answer from the fixture/).waitFor();
    const bytes = () => api.calls.filter(({ route }) => route.endsWith('/in')).map(({ body }) =>
      Buffer.from(body.data, 'base64').toString());
    for (const command of ['Escape', 'Control+c', 'Control+b', 'ArrowUp', 'Tab', 'Shift+Enter']) {
      await page.keyboard.press(command);
    }
    await waitFor(() => bytes().length >= 7, 'terminal keys reached the session');
    assert.deepEqual(bytes().slice(0, 7), ['a', '\x1b', '\x03', '\x02', '\x1b[A', '\t', '\r']);
    await page.getByRole('region', { name: 'reader', exact: true }).waitFor();

    const beforeQuery = bytes().length;
    api.send(1, '\x1b[6n\x1b]52;c;RklYVFVSRQ==\x07\x1b]0;Not the map title\x07'
      + '\x1b]4;1;#ff0000\x07\x1b]8;;https://example.com\x07link text\x1b]8;;\x07');
    await page.locator('.xterm-rows').getByText(/link text/).waitFor();
    assert.equal(bytes().length, beforeQuery);
    assert.equal(await page.locator('.xterm-rows a').count(), 0);
    assert.equal(await page.title(), 'Wolfmux Map');

    if (engine === 'chromium') {
      const range = await page.locator('.xterm-rows').evaluate((rows) => {
        const walker = document.createTreeWalker(rows, NodeFilter.SHOW_TEXT);
        let text;
        const words = 'answer from the fixture';
        while ((text = walker.nextNode())) {
          const offset = text.data.indexOf(words);
          if (offset < 0) continue;
          const selection = document.createRange();
          selection.setStart(text, offset);
          selection.setEnd(text, offset + words.length);
          const rect = selection.getBoundingClientRect();
          return { left: rect.left, right: rect.right, y: (rect.top + rect.bottom) / 2 };
        }
        return null;
      });
      assert.ok(range, 'fixture text has a selectable range');
      await page.mouse.move(range.left + 1, range.y);
      await page.mouse.down();
      await page.mouse.move(range.right - 1, range.y, { steps: 7 });
      await page.mouse.up();
      await page.keyboard.press('Meta+c');
      await page.waitForFunction(async () => (await navigator.clipboard.readText()).includes('answer from the fixture'));

      api.send(1, '\r\n\x1b[?2004hPaste ready');
      await page.locator('.xterm-rows').getByText(/Paste ready/).waitFor();
      await page.evaluate(() => navigator.clipboard.writeText('first\n\x1b[201~second\tlast'));
      await input.focus();
      await page.keyboard.press('Meta+v');
      await waitFor(() => bytes().includes('\x1b[200~first\r[201~second\tlast\x1b[201~'), 'bracketed paste is sanitized');
      assert.equal(await page.getByRole('group', { name: 'Confirm multiline paste' }).count(), 0);
      api.send(1, '\r\n\x1b[?2004lPaste needs confirmation');
      await page.locator('.xterm-rows').getByText(/Paste needs confirmation/).waitFor();
      await page.evaluate(() => navigator.clipboard.writeText('one\ntwo'));
      await page.keyboard.press('Meta+v');
      const question = page.getByRole('group', { name: 'Confirm multiline paste' });
      await question.waitFor();
      assert.equal(bytes().includes('one\rtwo'), false);
      await question.getByRole('button', { name: 'Paste lines' }).press('Enter');
      await waitFor(() => bytes().includes('one\rtwo'), 'confirmed paste reached the session');
    }

    await input.focus();
    await page.keyboard.press('ArrowDown');
    const refusal = page.getByText('Only the first part was typed. Look at the pane before you go on.', { exact: true });
    await refusal.waitFor();
    await page.keyboard.press('z');
    await waitFor(() => bytes().includes('z'), 'the next key uses the sequence after the refusal');
    assert.equal(await refusal.isVisible(), true);
    await refusal.waitFor({ state: 'hidden' });

    if (engine === 'chromium') {
      const ime = await context.newCDPSession(page);
      try {
        await input.focus();
        await input.evaluate((node) => node.addEventListener('compositionend', (event) => {
          window.terminalIME = { trusted: event.isTrusted, text: event.data };
        }, { once: true }));
        await ime.send('Input.imeSetComposition', { text: '日本', selectionStart: 2, selectionEnd: 2 });
        await ime.send('Input.insertText', { text: '日本' });
        await page.waitForFunction(() => window.terminalIME !== undefined);
        const result = await page.evaluate(() => window.terminalIME);
        assert.equal(result.text, '日本');
        if (result.trusted) await waitFor(() => bytes().includes('日本'), 'trusted composition reached the session');
        await page.keyboard.press('j');
        await waitFor(() => bytes().includes('j'), 'physical input still reached the session after composition');
        assert.equal(bytes().filter((value) => value === '日本').length, Number(result.trusted));
      } finally {
        await ime.detach();
      }
    }

    api.send(1, '\r\n\x1b[38;5;201mIndexed\x1b[0m \x1b[38;2;12;176;129;48;2;11;22;33mTrue color\x1b[0m '
      + '\x1b[7mInverse\x1b[0m \x1b[1mBold 海図\x1b[0m <style>body {}<\/style><b>literal<\/b>');
    const rows = page.locator('.xterm-rows');
    await rows.getByText(/Bold 海図/).waitFor();
    assert.equal(await rows.locator('style, b').count(), 0);
    assert.match(await rows.textContent(), /<style>body \{\}<\/style><b>literal<\/b>/);
    const rgb = rows.getByText('True color', { exact: true });
    await rgb.waitFor();
    assert.equal(await rgb.evaluate((span) => Boolean(span.style.color && span.style.backgroundColor)), true);

    api.send(1, '\r\n' + Array.from({ length: 20 }, (_, line) => 'Scrollback row ' + line).join('\r\n'));
    await page.locator('.xterm-rows').getByText(/Scrollback row 19/).waitFor();
    const terminalViewport = page.locator('.xterm-viewport');
    const scrollBottom = await terminalViewport.evaluate((node) => node.scrollTop);
    await page.locator('.xterm-screen').hover({ position: { x: 24, y: 18 } });
    await page.mouse.wheel(0, -120);
    await page.waitForFunction((bottom) => document.querySelector('.xterm-viewport').scrollTop < bottom, scrollBottom);
    await page.mouse.wheel(0, 999);
    if (engine === 'chromium') await page.screenshot({ path: join(output, 'terminal-panel-' + width + '.png') });
    api.unshare();
    await input.focus();
    if (engine === 'chromium') await page.keyboard.press('Meta+Shift+Enter');
    else await page.getByRole('button', { name: 'Large mode' }).click();
    const large = page.getByRole('dialog', { name: 'Large terminal' });
    await large.waitFor();
    await large.getByRole('button', { name: 'Lock', exact: true }).waitFor();
    const focusReports = api.calls.filter(({ route }) => route.endsWith('/focus')).map(({ body }) => body.focused);
    assert.ok(focusReports.includes(true) && focusReports.includes(false), 'focus changes reached the session');
    await page.emulateMedia({ colorScheme: 'dark' });
    await waitFor(() => api.calls.some(({ route, body }) => route.endsWith('/resize') && body.rows >= 20),
      'large mode resizes the pane');
    await terminalShowsLastRow(page);
    if (engine === 'chromium') await page.screenshot({ path: join(output, 'terminal-large-' + width + '.png') });
    await large.getByRole('button', { name: 'Back to panel' }).click();
    await large.waitFor({ state: 'hidden' });
    await terminalShowsLastRow(page);
    const initial = page.viewportSize();
    await page.setViewportSize({ width, height: initial.height - 120 });
    await terminalShowsLastRow(page);
    await page.setViewportSize(initial);
    if (width === 390) {
      await page.evaluate(() => {
        Object.defineProperty(visualViewport, 'height', { configurable: true, value: 430 });
        visualViewport.dispatchEvent(new Event('resize'));
      });
      await page.waitForFunction(() => {
        const drawer = document.querySelector('[data-terminal-keyboard]');
        return drawer?.getBoundingClientRect().bottom <= visualViewport.height;
      });
      await terminalShowsLastRow(page);
      await page.evaluate(() => {
        delete visualViewport.height;
        visualViewport.dispatchEvent(new Event('resize'));
      });
    }
    api.end();
    await page.getByText('The pane ended.', { exact: true }).waitFor();
    await page.getByRole('button', { name: 'Reconnect', exact: true }).click();
    await prompt.waitFor();
    await terminalShowsLastRow(page);
    await page.getByRole('button', { name: 'Back to team', exact: true }).click();
    await page.getByRole('region', { name: 'reader', exact: true }).waitFor({ state: 'hidden' });
    await page.getByRole('button', { name: 'Lock', exact: true }).waitFor();
    const other = await context.newPage();
    try {
      await other.goto(api.origin + '/?theme=islands#key=terminal-fixture');
      await other.getByText(/Terminals are open in another tab until \d{2}:\d{2}/).waitFor();
      const otherLock = other.getByRole('button', { name: 'Lock', exact: true });
      await otherLock.click();
      await otherLock.waitFor({ state: 'hidden' });
      assert.equal(api.calls.filter(({ route }) => route === '/lock').length, 1);
    } finally {
      await other.close();
    }
    assert.deepEqual(await page.evaluate(() => window.terminalCSP), []);
    assert.equal(await page.evaluate(() => window.terminalStyleErrors), 0);
    assert.deepEqual(errors, []);
  } catch (error) {
    console.error(engine + ' fixture state:', api.calls.slice(-12), api.frames.slice(-9), errors, await page.evaluate(() => ({
      csp: window.terminalCSP,
      active: document.activeElement?.outerHTML.slice(0, 180),
      rows: document.querySelector('.xterm-rows')?.textContent,
    })).catch(() => null));
    throw error;
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkScreenControl(browser, scenario) {
  const api = await mockTerminal();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  const hide = page.getByRole('button', { name: 'Hide screen', exact: true });
  const challenge = page.getByText('DEMO-1234', { exact: true });
  const terminal = page.locator('.xterm-rows');
  const request = (path) => api.calls.some(({ route }) => route.endsWith(path));
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByRole('button', { name: 'Find teams and agents' }).press('Enter');
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('reader');
    await directory.getByRole('button', { name: /^reader / }).press('Enter');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    await picture.press('Enter');
    await challenge.waitFor();

    if (scenario === 'hide while asking') {
      await hide.press('Enter');
      await challenge.waitFor({ state: 'hidden' });
      api.approve();
      const reads = api.screenReads;
      await page.waitForTimeout(1300);
      assert.equal(request('/open') || request('/out'), false);
      assert.equal(api.screenReads, reads);
      assert.equal(await terminal.count(), 0);
    } else if (scenario === 'picture fails while asking') {
      api.failScreen();
      await page.getByText('The live screen is not available right now.', { exact: true }).waitFor();
      assert.equal(await challenge.isVisible(), true);
      api.approve();
      await terminal.getByText('Fixture pane ready').waitFor();
      assert.equal(request('/open'), true);
      assert.equal(await hide.isVisible(), true);
    } else {
      api.approve();
      await terminal.getByText('Fixture pane ready').waitFor();
      assert.equal(await hide.isVisible(), true);
      await page.getByRole('button', { name: 'Large mode' }).press('Enter');
      const large = page.getByRole('dialog', { name: 'Large terminal' });
      await large.getByRole('button', { name: 'Hide screen', exact: true }).press('Enter');
      await waitFor(() => request('/close'), 'Hide screen closes the live terminal');
      await terminal.waitFor({ state: 'detached' });
      await page.getByLabel('Agent screen').waitFor({ state: 'hidden' });
      const reads = api.screenReads;
      await page.waitForTimeout(1300);
      assert.equal(api.screenReads, reads);
      await page.getByRole('button', { name: 'Show screen' }).waitFor();
    }
  } catch (error) {
    throw new Error(scenario, { cause: error });
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkUnlockOverlay(browser, width) {
  const api = await mockTerminal();
  const context = await browser.newContext({
    viewport: { width, height: width === 390 ? 844 : 900 },
    colorScheme: width === 390 ? 'dark' : 'light', reducedMotion: 'reduce',
  });
  const page = await context.newPage();
  page.setDefaultTimeout(10000);
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByRole('button', { name: 'Find teams and agents' }).press('Enter');
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('reader');
    await directory.getByRole('button', { name: /^reader / }).press('Enter');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    await page.getByText('Click or type here to unlock', { exact: true }).waitFor();
    if (width === 390) {
      await picture.focus();
      await page.keyboard.down('q');
    } else await picture.click();
    const overlay = page.getByRole('group', { name: 'Unlock terminal', exact: true });
    await overlay.getByText('Typing needs an unlock.', { exact: true }).waitFor();
    await overlay.getByText('DEMO-1234', { exact: true }).waitFor();
    const area = await picture.boundingBox();
    const prompt = await overlay.boundingBox();
    assert.ok(area && prompt && prompt.y >= area.y - 1 && prompt.y + prompt.height <= area.y + area.height + 1);
    await page.screenshot({ path: join(output, 'terminal-unlock-' + engine + '-' + width + '.png') });
    await page.keyboard.type('while waiting');
    assert.equal(api.calls.some(({ route }) => route === '/open' || route.endsWith('/in')), false);
    api.approve();
    const terminal = page.getByRole('textbox', { name: 'Agent terminal', exact: true });
    await terminal.waitFor();
    await page.waitForFunction(() => document.activeElement?.matches('.xterm-helper-textarea'));
    if (width === 390) {
      await page.keyboard.down('q');
      await page.keyboard.up('q');
    }
    await page.keyboard.press('a');
    await waitFor(() => api.calls.some(({ route }) => route.endsWith('/in')), 'the next key reached the terminal');
    assert.deepEqual(api.calls.filter(({ route }) => route.endsWith('/in')).map(({ body }) =>
      Buffer.from(body.data, 'base64').toString()), ['a']);
    await page.getByRole('button', { name: 'Back to team' }).press('Enter');
    await page.getByRole('region', { name: team, exact: true }).getByRole('button', { name: /^reader / }).press('Enter');
    await picture.click();
    await page.waitForFunction(() => document.activeElement?.matches('.xterm-helper-textarea'));
    assert.equal(api.calls.filter(({ route }) => route === '/ask').length, 1);
    assert.equal(api.calls.filter(({ route }) => route === '/open').length, 2);
  } finally {
    await context.close();
    await api.close();
  }
}

async function openFixtureAgent(page, role) {
  await page.getByRole('button', { name: 'Find teams and agents' }).press('Enter');
  const directory = page.getByRole('region', { name: 'Directory' });
  await directory.getByRole('searchbox').fill(role);
  await directory.getByRole('button', { name: new RegExp('^' + role + ' ') }).press('Enter');
}

async function checkSharedWidth(browser, cols, shots = output, scrollbarMode) {
  const api = await mockTerminal({ standingFixture: true, initialCols: cols });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 },
    deviceScaleFactor: 2, reducedMotion: 'reduce' });
  const page = await context.newPage();
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByText('Typing is on', { exact: true }).waitFor();
    await openFixtureAgent(page, 'reader');
    const drawer = page.locator('.bay-drawer:has(.bay-agent-pane)');
    await drawer.evaluate((node) => node.style.setProperty('width', '608px', 'important'));
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    await picture.press('Enter');
    const viewport = page.locator('.bay-terminal-viewport');
    const input = page.getByRole('textbox', { name: 'Agent terminal' });
    const hint = page.getByText('Open large to see the full width', { exact: true });
    await viewport.getByText(/Fixture pane ready/).waitFor();

    async function putRightEdge(columns, marker = 'RIGHT', row = 3) {
      const right = viewport.locator('.xterm-rows > div').filter({ hasText: new RegExp(marker + '$') });
      api.send(1, `\x1b[${row};1H` + '.'.repeat(columns - marker.length) + '\x1b[32m' + marker + '\x1b[0m');
      await right.waitFor({ timeout: 5000 });
      return right;
    }

    const dimensions = () => viewport.evaluate((node) => {
      const inner = node.querySelector('.xterm-viewport');
      return {
        view: node.clientWidth, content: node.scrollWidth,
        font: parseFloat(getComputedStyle(node.querySelector('.xterm-rows')).fontSize),
        grid: node.querySelector('.xterm-screen').offsetWidth, innerView: inner.clientWidth,
        gutter: inner.offsetWidth - inner.clientWidth,
      };
    });
    const waitForFit = (minFont) => page.waitForFunction((minimum) => {
      const node = document.querySelector('.bay-terminal-viewport');
      const rows = node.querySelector('.xterm-rows');
      return node.scrollWidth <= node.clientWidth && parseFloat(getComputedStyle(rows).fontSize) >= minimum;
    }, minFont);
    function fits({ view, content, font, grid, innerView }, minFont, columns = cols) {
      assert.ok(content <= view, `${columns} columns need ${content}px, but only ${view}px are visible at ${font}px font`);
      assert.ok(font >= minFont && font <= 13, `font is ${font}px, expected ${minFont}–13px`);
      assert.ok(grid <= innerView, `xterm's scrollbar leaves ${innerView}px for a ${grid}px grid`);
    }

    const right = await putRightEdge(cols);
    const initial = await dimensions();
    if (scrollbarMode) {
      assert.equal(initial.gutter > 0, scrollbarMode === 'Always', `${scrollbarMode} scrollbar gutter`);
    }
    if (cols === 102) {
      assert.equal(Math.round((await drawer.boundingBox()).width), 608, 'the narrow desktop case uses a 608px drawer');
      const fixed = initial;
      fits(fixed, 9);
      assert.equal(await hint.isVisible(), false);
      api.resize(102, 40);
      await putRightEdge(102, 'TALL', 40);
      fits(await dimensions(), 9);
      console.log(engine + ': 102 columns in 608px drawer', fixed);
      await page.screenshot({ path: join(shots, `terminal-${engine}-102-panel-608.png`) });
      if (scrollbarMode === 'Always') {
        await drawer.evaluate((node) => node.style.setProperty('width', '592px', 'important'));
        await hint.waitFor();
        const narrow = await dimensions();
        assert.equal(narrow.font, 9);
        assert.ok(narrow.grid <= narrow.view && narrow.content > narrow.view,
          'the vertical scrollbar beside the grid creates real sideways scroll distance');
      }
      await drawer.evaluate((node) => node.style.removeProperty('width'));
      await page.waitForFunction(() => document.querySelector('.bay-drawer').getBoundingClientRect().width > 608);
      await waitForFit(11);
      const desktop = await dimensions();
      fits(desktop, 11);
      console.log(engine + ': 102 columns in the wider drawer', desktop);
      const drawerWidth = (await drawer.boundingBox()).width;
      assert.ok(drawerWidth <= 760, 'the map retains space beside the widened drawer');
      await page.screenshot({ path: join(shots, `terminal-${engine}-102-panel.png`) });
      await page.setViewportSize({ width: 1100, height: 900 });
      await page.waitForFunction((width) => document.querySelector('.bay-drawer').getBoundingClientRect().width < width, drawerWidth);
      await waitForFit(11);
      fits(await dimensions(), 11);
      await page.setViewportSize({ width: 1440, height: 900 });
    } else {
      await hint.waitFor({ timeout: 3000 });
      const { font, content, view } = await dimensions();
      assert.equal(font, 9);
      assert.ok(content > view);
      assert.equal(await viewport.evaluate((node) => getComputedStyle(node).overflowX), 'scroll');
      const scrollbarHeight = await viewport.evaluate((node) => {
        const style = getComputedStyle(node);
        return node.offsetHeight - node.clientHeight - parseFloat(style.borderTopWidth) - parseFloat(style.borderBottomWidth);
      });
      assert.ok(scrollbarHeight >= 8, `a visible horizontal scrollbar occupies space even when idle (${scrollbarHeight}px)`);
      console.log(engine + ': 220 columns in 608px drawer', { font, content, view, scrollbarHeight });
      await page.screenshot({ path: join(shots, `terminal-${engine}-220-panel.png`) });
      await viewport.evaluate((node) => { node.scrollLeft = node.scrollWidth; });
      const rightEdge = (await right.boundingBox()).x + (await right.boundingBox()).width;
      assert.ok(rightEdge <= (await viewport.boundingBox()).x + view + 2, 'scrolling reveals the rightmost cell');
    }

    await input.focus();
    api.refuseNextInput();
    await input.press('u');
    await page.getByText('Click the screen and type again.', { exact: true }).waitFor();
    const enlarge = page.getByRole('button', { name: 'Large mode' });
    await enlarge.focus();
    assert.equal(await input.evaluate((node) => node === document.activeElement), false);
    await enlarge.press('Enter');
    const large = page.getByRole('dialog', { name: 'Large terminal' });
    await large.waitFor();
    await hint.waitFor({ state: 'hidden' });
    await waitForFit(cols === 102 ? 13 : 9);
    const largeSize = await dimensions();
    fits(largeSize, cols === 102 ? 13 : 9);
    console.log(engine + ': ' + cols + ' columns in Large mode', largeSize);
    await page.screenshot({ path: join(shots, `terminal-${engine}-${cols}-large.png`) });
    await large.getByRole('button', { name: 'Back to panel' }).press('Enter');
    await large.waitFor({ state: 'hidden' });

    const nextColumns = cols === 102 ? 220 : 102;
    api.resize(nextColumns);
    await putRightEdge(nextColumns, 'NEW');
    if (cols === 102) await hint.waitFor();
    else {
      await hint.waitFor({ state: 'hidden' });
      fits(await dimensions(), 9, nextColumns);
    }
    assert.deepEqual(api.calls.filter(({ route }) => route.endsWith('/resize')), [],
      'fitting a shared pane does not ask tmux to resize');
    console.log(engine + ': ' + cols + ' shared columns passed in panel and Large mode' +
      (scrollbarMode ? ' with ' + scrollbarMode + ' scrollbars.' : '.'));
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkOpeningKeepsFocus(browser, field, delay) {
  const api = await mockTerminal({ standingFixture: true });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
  const page = await context.newPage();
  let releaseOpen;
  const allowOpen = new Promise((resolve) => { releaseOpen = resolve; });
  try {
    await page.route('**/api/term/open', async (route) => {
      await allowOpen;
      await new Promise((resolve) => setTimeout(resolve, delay));
      await route.continue();
    });
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByText('Typing is on', { exact: true }).waitFor();
    await openFixtureAgent(page, 'reader');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    const opening = page.waitForRequest('**/api/term/open');
    await picture.press('Enter');
    await opening;

    if (field === 'chat') await page.getByText('Send a note', { exact: true }).click();
    else {
      await page.getByRole('region', { name: 'Agent pane' }).evaluate((pane) => {
        const input = document.createElement('input');
        input.setAttribute('aria-label', 'Draft title');
        pane.append(input);
      });
    }
    const editor = page.getByRole('textbox', { name: field === 'chat' ? 'Message' : 'Draft title', exact: true });
    await editor.fill('First part');
    const focused = await editor.elementHandle();
    releaseOpen();
    await page.locator('.xterm-rows').getByText('Fixture pane ready').waitFor();
    const keptFocus = await focused.evaluate((node) => node === document.activeElement);
    await page.keyboard.type(' stays here');
    assert.equal(keptFocus, true,
      `${field} focus stayed after the ${delay} ms terminal open`);
    assert.equal(await editor.inputValue(), 'First part stays here');
    assert.equal(api.calls.some(({ route }) => route.endsWith('/in')), false);

    const terminal = page.getByRole('textbox', { name: 'Agent terminal' });
    await terminal.focus();
    await page.keyboard.press('a');
    await page.locator('.xterm-rows').getByText('answer from the fixture').waitFor();
    assert.equal(await editor.inputValue(), 'First part stays here');
    console.log(engine + ': ' + field + ' kept focus while the terminal opened (' + delay + ' ms).');
  } finally {
    releaseOpen();
    await context.close();
    await api.close();
  }
}

async function checkCancelAndSwitch(browser) {
  const api = await mockTerminal({ privateFixture: true, longPicture: true });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  const picture = page.getByLabel('Agent screen');
  const overlay = page.getByRole('group', { name: 'Unlock terminal' });
  const code = overlay.getByText('DEMO-1234', { exact: true });
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await openFixtureAgent(page, 'reader');
    await picture.waitFor();
    await picture.dispatchEvent('click');
    await picture.dispatchEvent('keydown', { key: 'q' });
    const lastLine = await page.waitForFunction(() => {
      const node = document.querySelector('.bay-live-screen');
      const text = node?.firstChild;
      const contents = text?.textContent;
      if (!contents?.endsWith('Read-only fixture line 39')) return false;
      const range = document.createRange();
      range.setStart(text, contents.lastIndexOf('\n') + 1);
      range.setEnd(text, contents.length);
      const { x, top, bottom, width, height } = range.getBoundingClientRect();
      const clips = [node, node.closest('.bay-scroll'), node.closest('.bay-drawer')];
      const within = clips.every((element) => {
        const edge = element.getBoundingClientRect().top + element.clientTop;
        return top >= edge - 0.5 && bottom <= edge + element.clientHeight + 0.5;
      });
      return height > 0 && within && { x, y: top + height / 2, width };
    }, null, { timeout: 5000 });
    const line = await lastLine.jsonValue();
    await page.mouse.move(line.x + 1, line.y);
    await page.mouse.down();
    await page.mouse.move(line.x + line.width - 1, line.y, { steps: 6 });
    await page.mouse.up();
    assert.equal(await page.evaluate(() => window.getSelection().toString()), 'Read-only fixture line 39');
    const bottom = await picture.evaluate((node) => node.scrollTop);
    await picture.hover();
    await page.mouse.wheel(0, -110);
    await page.waitForFunction((previous) => document.querySelector('.bay-live-screen').scrollTop < previous, bottom);
    await page.waitForTimeout(340);
    assert.equal(api.calls.some(({ route }) => route === '/ask'), false);

    await picture.press('Enter');
    await code.waitFor();
    await page.keyboard.press('Escape');
    await overlay.waitFor({ state: 'hidden' });
    assert.equal(await picture.evaluate((node) => node === document.activeElement), true);
    await picture.press('Enter');
    await code.waitFor();
    await overlay.getByRole('button', { name: 'Cancel' }).press('Enter');
    await overlay.waitFor({ state: 'hidden' });
    assert.equal(await picture.evaluate((node) => node === document.activeElement), true);

    await picture.press('Enter');
    await code.waitFor();
    await openFixtureAgent(page, 'lead');
    await page.getByRole('button', { name: 'Unlock to open private screen' }).waitFor();
    await overlay.waitFor({ state: 'hidden' });
    api.approve();
    await page.waitForTimeout(1300);
    assert.equal(api.calls.some(({ route }) => route === '/open'), false);
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkNewestTerminal(browser, width, height, keyboard, minimumHeight, approval = false, typing = false) {
  const marker = 'Newest terminal line END';
  const sample = structuredClone(snapshot);
  const fixtureTeam = sample.projects[0].teams[0];
  fixtureTeam.lead_role = 'keeper';
  Object.assign(fixtureTeam.counts, { open: 1, in_progress: 1 });
  Object.assign(fixtureTeam.agents[0], {
    created_at: now,
    tasks: [{ id: 't27', status: 'in_progress', title: 'Check the channel marks before the crossing', since: now }],
    doing: { kind: 'reading', text: typing ?
      'Checking both channels against the latest tide tables and marking discrepancies for the next crossing.' :
      'Checking the chart', at: now },
    ...(approval && { approval: { since: now } }),
  });
  if (approval) {
    sample.human_requests = { asks: [{
      project, id: 'm15', digest: 'a'.repeat(64), asker: team + '.reader', subject: 'Which chart should open?',
      body: 'Which chart should open?', at: now, task: 't27', task_state: 'in_progress',
    }], count: 1, more: false, unread: [] };
  }
  const api = await mockTerminal({ standingFixture: true, initialCols: 102, initialRows: 40,
    initialOutput: '\x1b[40;1H' + marker, sample });
  const page = await browser.newPage({ viewport: { width, height }, reducedMotion: 'reduce', deviceScaleFactor: 2 });
  page.setDefaultTimeout(15000);
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await page.getByText('Typing is on', { exact: true }).waitFor({ timeout: 20000 });
    // The first snapshot replaces the directory button. Wait for the fixture summary before pressing it.
    await page.locator('.bay-brand').getByText('1 active team · 1 running · 0 stopped', { exact: true })
      .waitFor({ state: 'attached' });
    await openFixtureAgent(page, 'reader');
    const summary = page.locator('.bay-agent-summary');
    await summary.getByText('Doing now', { exact: true }).waitFor();
    if (approval) {
      await summary.getByText(/^Permission needed/).waitFor();
      await summary.getByRole('link', { name: 'Waiting for an answer' }).waitFor();
    }
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    await picture.press('Enter');
    const line = page.locator('.xterm-rows > div').filter({ hasText: marker });
    await line.waitFor();
    const details = summary.getByRole('button', { name: 'Agent details' });
    if (typing) {
      await details.click();
      assert.equal(await details.getAttribute('aria-expanded'), 'true');
      await page.locator('.xterm-helper-textarea').press('q');
      await page.waitForFunction(() =>
        document.querySelector('.bay-agent-summary-details')?.getAttribute('aria-expanded') === 'false');
      assert.ok(api.calls.some(({ route, body }) => route.endsWith('/in') &&
        Buffer.from(body.data, 'base64').toString() === 'q'));
    }
    if (keyboard) {
      await page.evaluate(() => {
        Object.defineProperty(visualViewport, 'height', { configurable: true, value: 430 });
        visualViewport.dispatchEvent(new Event('resize'));
      });
      await page.locator('[data-terminal-keyboard]').waitFor();
    }
    await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    const metrics = await line.evaluate((row) => {
      const drawer = row.closest('.bay-drawer');
      const clip = (element) => {
        const top = element.getBoundingClientRect().top + element.clientTop;
        return [top, top + element.clientHeight];
      };
      const clips = [row.closest('.bay-terminal-viewport'), drawer.querySelector('.bay-scroll'), drawer];
      const { offsetTop, height } = visualViewport;
      const zones = [...clips.map(clip), [offsetTop, offsetTop + height]];
      const top = Math.max(...zones.map((zone) => zone[0]));
      const bottom = Math.min(...zones.map((zone) => zone[1]));
      const newest = row.getBoundingClientRect();
      const summary = drawer.querySelector('.bay-agent-summary').getBoundingClientRect();
      return {
        summaryHeight: summary.height, visibleTerminalHeight: bottom - top,
        summaryFits: summary.top >= offsetTop && summary.bottom <= offsetTop + height,
        newestFullyVisible: newest.height > 0 && newest.top >= top - 0.5 && newest.bottom <= bottom + 0.5,
        clip: [top, bottom], newest: [newest.top, newest.bottom],
      };
    });
    const layout = `${width}x${height}${keyboard ? '-keyboard' : ''}${approval ? '-approval' : ''}${typing ? '-typing' : ''}`;
    const context = `${layout}: ${JSON.stringify(metrics)}`;
    assert.ok(metrics.summaryFits, 'the whole summary fits on open: ' + context);
    assert.ok(metrics.newestFullyVisible, 'the whole newest live row is visible on open: ' + context);
    assert.ok(metrics.visibleTerminalHeight >= minimumHeight, 'the terminal has room for its rows: ' + context);
    if (width < 600 || height <= 500) {
      assert.equal(await details.getAttribute('aria-expanded'), 'false');
    }
    console.log(engine + ': newest live row ' + context);
    await page.screenshot({ path: join(output, 'terminal-newest-' + layout + '.png') });
    if (typing) {
      await details.click();
      assert.equal(await details.getAttribute('aria-expanded'), 'true');
    }
  } finally {
    await page.close();
    await api.close();
  }
}

async function checkNewestTerminalLayouts(browser) {
  for (const layout of [[1440, 900, false, 376], [390, 844, false, 214], [390, 844, true, 70], [667, 375, false, 70],
    [390, 844, false, 196, true], [667, 375, false, 55, true],
    [667, 375, false, 70, false, true], [667, 375, false, 55, true, true]]) {
    await checkNewestTerminal(browser, ...layout);
  }
}

async function checkPrivateScreen(browser) {
  const api = await mockTerminal({ privateFixture: true });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  const opens = () => api.calls.filter(({ route }) => route === '/open');
  const rows = page.locator('.xterm-rows');
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await openFixtureAgent(page, 'lead');
    const locked = page.getByRole('button', { name: 'Unlock to open private screen' });
    await locked.waitFor();
    await page.getByText('This screen can show private memory.', { exact: true }).waitFor();
    assert.equal(await page.getByLabel('Agent screen').isVisible(), false);
    await locked.dispatchEvent('click');
    assert.equal(opens().length, 0);
    await locked.press('Enter');
    await page.getByText('DEMO-1234', { exact: true }).waitFor();
    assert.equal(opens().length, 0);
    api.approve();
    await rows.getByText(privateWords, { exact: true }).waitFor();
    assert.equal(opens()[0].body.role, 'lead');
    await page.getByRole('button', { name: 'Back to team' }).press('Enter');
    await openFixtureAgent(page, 'lead');
    const unlocked = page.getByRole('button', { name: 'Open private screen', exact: true });
    await unlocked.waitFor();
    await page.waitForTimeout(450);
    assert.equal(opens().length, 1);
    assert.equal(await rows.count(), 0);
    await unlocked.press('Enter');
    await rows.getByText(privateWords, { exact: true }).waitFor();
    assert.equal(opens().length, 2);
    api.send(1, '\x1b]0;' + privateWords + '\x07');
    await page.getByRole('button', { name: 'Lock', exact: true }).press('Enter');
    await rows.waitFor({ state: 'detached' });
    assert.equal(await page.evaluate((words) => {
      const browserState = [document.documentElement.outerHTML, document.title,
        JSON.stringify(localStorage), JSON.stringify(sessionStorage)];
      return browserState.some((value) => value.includes(words));
    }, privateWords), false);
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkStandingRight(browser) {
  const api = await mockTerminal({ privateFixture: true, standingFixture: true });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
  const page = await context.newPage();
  const calls = (path) => api.calls.filter(({ route }) => route === path || route.endsWith(path));
  const rows = page.locator('.xterm-rows');
  const picture = page.getByLabel('Agent screen');
  const overlay = page.getByRole('group', { name: 'Unlock terminal' });
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await waitFor(() => calls('/session').length === 1, 'the app gets one session right without a code');
    await openFixtureAgent(page, 'reader');
    await picture.waitFor();
    await picture.dispatchEvent('click');
    assert.equal(calls('/open').length, 0);
    api.refuseNextOpen();
    await picture.press('Enter');
    await page.getByText('Click the screen and type again.', { exact: true }).waitFor();
    assert.equal(await overlay.isVisible(), false);
    assert.equal(calls('/open').length, 1);
    await picture.press('Enter');
    await rows.getByText('Fixture pane ready').waitFor();
    await page.waitForFunction(() => document.activeElement?.matches('.xterm-helper-textarea'));
    assert.equal(await overlay.isVisible(), false);
    assert.equal(calls('/ask').length, 0);

    api.refuseNextInput();
    await page.keyboard.press('x');
    await page.getByText('Click the screen and type again.', { exact: true }).waitFor();
    await page.keyboard.press('a');
    await rows.getByText('answer from the fixture', { exact: false }).waitFor();
    assert.deepEqual(calls('/in').map(({ body }) => body.seq), [1, 1]);

    const opens = calls('/open').length;
    const output = calls('/out').length;
    api.lockScreen();
    await rows.waitFor({ state: 'detached' });
    await waitFor(() => calls('/out').length > output, 'the page tried to recover the existing stream');
    api.unlockScreen();
    await rows.getByText('Fixture pane ready').waitFor();
    assert.equal(calls('/open').length, opens);
    assert.equal(new Set(calls('/out').map(({ route }) => route)).size, 1);

    await page.evaluate(() => {
      Object.defineProperty(document, 'hidden', { configurable: true, value: true });
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await waitFor(() => api.calls.some(({ route }) => route === '/close'), 'hiding closes the app terminals');
    assert.equal(calls('/lock').length, 0);
    await page.evaluate(() => {
      delete document.hidden;
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await openFixtureAgent(page, 'lead');
    const privateScreen = page.getByRole('button', { name: 'Open private screen', exact: true });
    await privateScreen.waitFor();
    assert.equal(calls('/open').length, opens);
    await privateScreen.press('Enter');
    await rows.getByText(privateWords, { exact: true }).waitFor();
    api.idle();
    await privateScreen.waitFor();
    assert.equal(calls('/session').length, 1);
    await privateScreen.press('Enter');
    await rows.getByText(privateWords, { exact: true }).waitFor();
    assert.equal(calls('/session').length, 1);
    const privateOpens = calls('/open').length;
    const privateReads = calls('/out').length;
    api.lockScreen();
    await rows.waitFor({ state: 'detached' });
    await waitFor(() => calls('/out').length > privateReads, 'the page asked for the private output during the lock');
    api.unlockScreen();
    await privateScreen.waitFor();
    await page.waitForTimeout(2500);  // The page asks again each second: nothing may come back.
    assert.equal(await page.getByText(privateWords, { exact: true }).count(), 0);
    assert.equal(calls('/open').length, privateOpens);
    await privateScreen.press('Enter');
    await rows.getByText(privateWords, { exact: true }).waitFor();
    assert.equal(calls('/open').length, privateOpens + 1);
    api.idle();
    api.revokeSecret();
    await privateScreen.press('Enter');
    await rows.getByText(privateWords, { exact: true }).waitFor();
    assert.equal(calls('/session').length, 2);

    await page.getByRole('button', { name: 'Turn typing off', exact: true }).press('Enter');
    await rows.waitFor({ state: 'detached' });
    assert.equal(calls('/off').length, 1);
    assert.equal(calls('/lock').length, 0);
    await page.getByRole('button', { name: 'Unlock to open private screen' }).press('Enter');
    await overlay.getByText('DEMO-1234', { exact: true }).waitFor();
    assert.equal(calls('/session').length, 2);
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkPressDuringRead(browser, standingFixture = false) {
  const api = await mockTerminal({ standingFixture });
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
  const page = await context.newPage();
  page.setDefaultTimeout(6000);
  let releaseFirst;
  const first = new Promise((resolve) => { releaseFirst = resolve; });
  let failNext;
  const next = new Promise((resolve) => { failNext = resolve; });
  let queued;
  const pendingRead = new Promise((resolve) => { queued = resolve; });
  let reads = 0;
  try {
    await page.route('**/api/live?*', async (route) => {
      reads += 1;
      if (reads === 1) {
        await first;
        await route.continue();
      } else if (reads === 2) {
        queued();
        await next;
        await route.fulfill({ status: 500, json: {} });
      } else await route.continue();
    });
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await openFixtureAgent(page, 'reader');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor({ state: 'attached' });
    assert.equal(await picture.isVisible(), false);
    await picture.press('Enter');
    assert.equal(await picture.evaluate((node) => node === document.activeElement), false);
    assert.equal(api.calls.some(({ route }) => route === '/ask' || route === '/open'), false);
    console.log(engine + ': Enter sent to the mounted, hidden picture produced no focus and no unlock request.');

    releaseFirst();
    await picture.waitFor();
    const overlay = page.getByRole('group', { name: 'Unlock terminal' });
    if (!standingFixture) {
      await picture.press('Enter');
      await overlay.getByText('DEMO-1234', { exact: true }).waitFor();
      await overlay.getByRole('button', { name: 'Cancel' }).press('Enter');
    }
    await pendingRead;

    await page.evaluate(() => {
      const schedule = window.setTimeout;
      window.setTimeout = (callback, delay, ...args) => {
        if (delay !== 300) return schedule(callback, delay, ...args);
        window.releasePicturePress = () => callback(...args);
        return schedule(() => {}, 60000);
      };
    });
    await picture.click();
    await page.waitForFunction(() => typeof window.releasePicturePress === 'function');
    failNext();
    await picture.waitFor({ state: 'hidden' });
    await page.evaluate(() => window.releasePicturePress());
    if (standingFixture) {
      await page.locator('.xterm-rows').getByText('Fixture pane ready').waitFor();
      assert.equal(api.calls.filter(({ route }) => route === '/open').length, 1);
      assert.equal(api.calls.some(({ route }) => route === '/ask'), false);
    } else await overlay.getByText('DEMO-1234', { exact: true }).waitFor();
    console.log(engine + ': a trusted picture click survives a failed read during its selection delay.');
  } finally {
    releaseFirst();
    failNext();
    await context.close();
    await api.close();
  }
}

async function checkHideContrast(browser) {
  const api = await mockTerminal();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: 'dark' });
  const page = await context.newPage();
  const ratios = {};
  try {
    await page.goto(api.origin + '/?theme=archipelago#key=terminal-fixture');
    await openFixtureAgent(page, 'reader');
    const picture = page.getByLabel('Agent screen');
    await picture.waitFor();
    const hide = page.getByRole('button', { name: 'Hide screen', exact: true });
    const ratio = () => hide.evaluate((node) => {
      const style = getComputedStyle(node);
      const channels = (color) => color.match(/[\d.]+/g).map(Number);
      const blend = (front, behind, alpha = 1) => behind.map((back, i) => front[i] * alpha + back * (1 - alpha));
      const channel = (value) => value <= 10.31475 ? value / 3294.6 : ((value / 255 + 0.055) / 1.055) ** 2.4;
      const luminance = (rgb) => rgb.map(channel).reduce((sum, value, i) => sum + value * [0.2126, 0.7152, 0.0722][i], 0);
      const panel = [16, 40, 58];
      const background = channels(style.backgroundColor);
      const fill = blend(background, panel, background[3]);
      const opacity = Number(style.opacity);
      const dark = luminance(blend(fill, panel, opacity));
      const light = luminance(blend(channels(style.color), panel, opacity));
      return (Math.max(light, dark) + 0.05) / (Math.min(light, dark) + 0.05);
    });
    await page.mouse.move(4, 4);
    ratios.rest = await ratio();
    await hide.hover();
    ratios.hover = await ratio();
    await page.mouse.move(4, 4);
    // WebKit's default macOS tab order skips buttons unless Option is held.
    await picture.press(engine === 'webkit' ? 'Alt+Shift+Tab' : 'Shift+Tab');
    assert.equal(await hide.evaluate((node) => node.matches(':focus-visible')), true);
    ratios.focus = await ratio();
    await hide.evaluate((node) => { node.disabled = true; });
    ratios.disabled = await ratio();
    console.log(engine + ': Hide screen contrast', ratios);
    for (const [state, value] of Object.entries(ratios)) assert.ok(value >= 4.5, state + ' contrast is ' + value);
  } finally {
    await context.close();
    await api.close();
  }
}

async function checkAgentPanelScroll(browser) {
  const task = { id: 't12', title: 'Verify gift-wrap checkout', status: 'in_progress', class: 'code' };
  const fixtureTeam = snapshot.projects[0].teams[0];
  const queuedTasks = Array.from({ length: 20 }, (_, i) => ({
    id: `t${i + 13}`, title: `Check checkout totals for sample order ${i + 1}`, status: 'open', class: 'code',
  }));
  const sample = {
    ...snapshot,
    projects: [{ id: project, teams: [{
      ...fixtureTeam, agents: [{ ...agent, branch: 'checkout', tasks: [task, ...queuedTasks] }],
    }] }],
  };
  const api = await mockTerminal({ longPicture: true, sample });
  const failures = [];
  try {
    for (const theme of ['islands', 'archipelago']) {
      const islands = theme === 'islands';
      const sizes = [[1440, 900], [1440, 600], [320, 700]];
      if (!islands) sizes.push([1440, 300]);
      for (const [width, height] of sizes) {
        const label = `${theme}-${width}x${height}`;
        const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 2,
          reducedMotion: 'reduce' });
        try {
          const page = await context.newPage();
          page.setDefaultTimeout(8000);
          await page.goto(`${api.origin}/?theme=${theme}#key=terminal-fixture`);
          if (!islands) await openFixtureAgent(page, agent.role);
          else {
            await page.getByRole('button', { name: 'Directory', exact: true }).click();
            await page.locator('.wm-member').filter({ hasText: agent.role }).click();
          }
          const scroll = islands ? '.wm-detail-body' : height <= 360 ? '.bay-drawer' : '.bay-drawer > .bay-scroll';
          const lastRow = page.locator('.wm-detail-body .wm-task').last();
          const ping = page.getByRole('button', { name: 'Ping ' + team + ' ' + agent.role, exact: true });
          if (!islands) await page.getByLabel('Agent screen').waitFor();
          const measure = (control) => control.evaluate((node, selector) => {
            const pane = node.closest(selector);
            const box = pane.getBoundingClientRect();
            const rect = node.getBoundingClientRect();
            return { left: box.left, top: box.top, bottom: box.bottom, controlBottom: rect.bottom,
              scrollTop: pane.scrollTop, overflow: pane.scrollHeight - pane.clientHeight,
              rail: pane.offsetWidth - pane.clientWidth,
              thumb: getComputedStyle(pane, '::-webkit-scrollbar-thumb').backgroundColor,
              fits: rect.top >= Math.max(0, box.top) - 1 && rect.bottom <= Math.min(innerHeight, box.bottom) + 1 };
          }, scroll);
          const initial = await measure(islands ? lastRow : ping);
          await page.screenshot({ path: join(output, `${label}-panel.png`) });
          console.log(label, 'initial', initial);
          assert.ok(initial.bottom <= height && initial.bottom > initial.top, 'panel has a viewport-sized scroll area');

          const wheelTo = async (control) => {
            const from = await measure(control);
            if (!from.fits) {
              await page.mouse.move(from.left + 4, (from.top + from.bottom) / 2);
              await page.mouse.wheel(0, Math.max(1, from.controlBottom - from.bottom + 12));
              await waitFor(async () => (await measure(control)).fits, 'wheel reveals the whole control');
              assert.ok((await measure(control)).scrollTop > from.scrollTop, 'the agent panel itself scrolls');
            }
          };
          if (islands) {
            assert.ok(initial.overflow > 0, 'the Islands fixture exercises an overflowing agent panel');
            await wheelTo(lastRow);
            await page.screenshot({ path: join(output, `${label}-reached.png`) });
            console.log(label, 'wheel reveals the last task row');
            continue;
          }
          await wheelTo(ping);

          const controls = page.locator(scroll).locator('button:enabled:visible, a[href]:visible, summary:visible, [tabindex="0"]:visible');
          const last = controls.last();
          await wheelTo(last);
          for (const control of [ping, last]) {
            await control.evaluate((node, selector) => {
              const pane = node.closest(selector);
              const stops = [...pane.querySelectorAll('button, a[href], summary, [tabindex="0"]')].filter((item) =>
                item.getClientRects().length && item.tabIndex >= 0 && !item.disabled);
              stops[stops.indexOf(node) - 1].focus({ preventScroll: true });
              pane.scrollTop = 0;
            }, scroll);
            await page.keyboard.press(engine === 'webkit' ? 'Alt+Tab' : 'Tab');
            assert.equal(await control.evaluate((node) => document.activeElement === node), true, 'Tab focuses the control');
            assert.ok((await measure(control)).fits, 'the focused control is fully in view');
            if (control === ping) await page.screenshot({ path: join(output, `${label}-ping.png`) });
          }
          await page.screenshot({ path: join(output, `${label}-reached.png`) });
          if (initial.overflow > 0 && engine === 'chromium') {
            assert.ok(initial.rail >= 6 && initial.thumb !== 'rgba(0, 0, 0, 0)',
              'content below the fold has a visible scrollbar');
          }
          console.log(label, 'scrollbar, wheel and Tab passed');
        } catch (error) {
          console.log(label, 'failed:', error.message);
          failures.push(new Error(label, { cause: error }));
        } finally {
          await context.close();
        }
      }
    }
  } finally {
    await api.close();
  }
  if (failures.length) throw new AggregateError(failures, 'Agent panel scrolling');
}

async function checkStanding(browser) {
  await checkStandingRight(browser);
  await checkPressDuringRead(browser, true);
  console.log(engine + ': standing terminal right passed.');
}

const chromiumOptions = {
  headless: true, executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM, ignoreDefaultArgs: ['--hide-scrollbars'],
  args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
};

async function chromiumBinary() {
  if (chromiumOptions.executablePath) return resolve(chromiumOptions.executablePath);
  const browser = await chromium.launch(chromiumOptions);
  try {
    const session = await browser.newBrowserCDPSession();
    const { arguments: args } = await session.send('Browser.getBrowserCommandLine');
    return args[0];
  } finally {
    await browser.close();
  }
}

async function checkMacSharedWidths(widths) {
  const binary = await chromiumBinary();
  const temp = await mkdtemp(join(output, '.scrollbar-browser-'));
  const wrapper = join(temp, 'chromium');
  try {
    // Cocoa reads this preference from the browser process arguments. The wrapper
    // supplies the value without changing any system or user defaults.
    await writeFile(wrapper,
      '#!/bin/sh\nexec "$WOLFMUX_WIDTH_CHROMIUM" "$@" -AppleShowScrollBars "$WOLFMUX_WIDTH_SCROLLBARS"\n',
      { mode: 0o700 });
    for (const mode of ['Always', 'WhenScrolling']) {
      const shots = join(output, mode);
      await mkdir(shots, { recursive: true });
      const browser = await chromium.launch({ ...chromiumOptions, executablePath: wrapper,
        env: { ...process.env, WOLFMUX_WIDTH_CHROMIUM: binary, WOLFMUX_WIDTH_SCROLLBARS: mode },
      });
      try {
        for (const cols of widths) await checkSharedWidth(browser, cols, shots, mode);
      } finally {
        await browser.close();
      }
    }
  } finally {
    await rm(temp, { recursive: true, force: true });
  }
}

(async () => {
  await mkdir(output, { recursive: true });
  const widthOnly = process.env.TERMINAL_WIDTH_ONLY;
  const widths = widthOnly && widthOnly !== 'both' ? [Number(widthOnly)] : [102, 220];
  assert.ok(widths.every((cols) => cols === 102 || cols === 220), 'width must be 102, 220, or both');
  const macChromium = engine === 'chromium' && process.platform === 'darwin';
  if (widthOnly && macChromium) return await checkMacSharedWidths(widths);
  const browser = engine === 'webkit' ? await webkit.launch({ headless: true }) : await chromium.launch(chromiumOptions);
  try {
    if (widthOnly) {
      for (const cols of widths) await checkSharedWidth(browser, cols);
      return;
    }
    if (process.env.TERMINAL_FOCUS_ONLY) {
      return await checkOpeningKeepsFocus(browser, process.env.TERMINAL_FOCUS_ONLY,
        Number(process.env.TERMINAL_FOCUS_DELAY ?? 400));
    }
    if (process.env.TERMINAL_STANDING_ONLY) return await checkStanding(browser);
    if (process.env.TERMINAL_PRESS_ONLY) return await checkPressDuringRead(browser);
    if (process.env.TERMINAL_CONTRAST_ONLY) return await checkHideContrast(browser);
    if (process.env.TERMINAL_AGENT_SCROLL_ONLY) return await checkAgentPanelScroll(browser);
    if (process.env.TERMINAL_NEWEST_ONLY) return await checkNewestTerminalLayouts(browser);
    await checkPressDuringRead(browser);
    await checkHideContrast(browser);
    await checkAgentPanelScroll(browser);
    for (const width of [1440, 390]) await checkUnlockOverlay(browser, width);
    console.log(engine + ': screen unlock overlay passed at 1440 and 390.');
    await checkCancelAndSwitch(browser);
    await checkPrivateScreen(browser);
    console.log(engine + ': cancellation, switching, selection, and private-screen checks passed.');
    if (process.env.TERMINAL_OVERLAY_ONLY) return;
    await checkNewestTerminalLayouts(browser);
    for (const field of ['chat', 'other']) {
      for (const delay of [400, 1200]) await checkOpeningKeepsFocus(browser, field, delay);
    }
    await checkStanding(browser);
    if (!macChromium) for (const cols of widths) await checkSharedWidth(browser, cols);
    for (const scenario of ['hide while asking', 'hide while live', 'picture fails while asking']) {
      await checkScreenControl(browser, scenario);
    }
    console.log(engine + ': three screen and terminal privacy scenarios passed.');
    for (const width of [1440, 390]) await check(browser, width);
  } finally {
    await browser.close();
  }
  if (macChromium) await checkMacSharedWidths(widths);
  console.log(engine + ': terminal and strict CSP passed at 1440 and 390.');
})().catch((error) => { console.error(error); process.exitCode = 1; });
