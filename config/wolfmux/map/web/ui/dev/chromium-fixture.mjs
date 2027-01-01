import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

export const visible = (sel) => '[...document.querySelectorAll(' + JSON.stringify(sel) + ')].filter(e=>e.getClientRects().length)';

export async function openFixtureBrowser(base, output) {
  const chrome = process.env.WOLFMUX_PREVIEW_CHROMIUM;
  assert.ok(chrome, 'Set WOLFMUX_PREVIEW_CHROMIUM to an installed Chromium executable');
  assert.equal(typeof WebSocket, 'function', 'This check needs the Node WebSocket API');
  const profile = await mkdtemp(join(output, 'chromium-profile-'));
  const browser = spawn(chrome, ['--headless', '--remote-debugging-port=0', '--disable-background-networking', '--enable-unsafe-swiftshader',
    '--user-data-dir=' + profile, 'about:blank']);
  const version = await new Promise((done, fail) => {
    let output = '';
    browser.stderr.on('data', (chunk) => {
      output += chunk;
      const url = output.match(/DevTools listening on (ws:\/\/[^\s]+)/)?.[1];
      if (url) done(new URL(url));
    });
    browser.once('error', fail);
    browser.once('exit', (code) => fail(new Error('Chromium exited ' + code + '\n' + output)));
  });
  const targets = await (await fetch('http://' + version.host + '/json/list')).json();
  const ws = new WebSocket(targets.find(({ type }) => type === 'page').webSocketDebuggerUrl);
  await once(ws, 'open');
  let id = 0;
  const pending = new Map();
  const errors = [];
  const external = new Set();
  ws.addEventListener('message', ({ data }) => {
    const message = JSON.parse(data);
    if (message.id) {
      const { done, fail } = pending.get(message.id);
      pending.delete(message.id);
      if (message.error) fail(new Error(JSON.stringify(message.error)));
      else done(message.result);
    }
    if (message.method === 'Runtime.exceptionThrown') errors.push(message.params.exceptionDetails.exception?.description);
    if (message.method === 'Network.requestWillBeSent') {
      const { url } = message.params.request;
      if (url.startsWith('http') && !url.startsWith(base + '/')) external.add(url);
    }
  });
  function send(method, params) {
    const request = ++id;
    return new Promise((done, fail) => {
      pending.set(request, { done, fail });
      ws.send(JSON.stringify({ id: request, method, params }));
    });
  }
  async function evaluate(expression) {
    const response = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (response.exceptionDetails) throw new Error(response.exceptionDetails.exception.description);
    return response.result.value;
  }
  async function waitFor(expression) {
    for (let attempt = 0; attempt < 200; attempt += 1) {
      if (await evaluate(expression)) return;
      await delay(100);
    }
    throw new Error('Timed out: ' + expression + '\n' + (await evaluate('document.body.innerText')).slice(0, 2400));
  }
  async function close() {
    ws.close();
    browser.kill();
    await once(browser, 'exit');
    await rm(profile, { recursive: true, force: true });
  }
  return { send, evaluate, waitFor, errors, external, close };
}
