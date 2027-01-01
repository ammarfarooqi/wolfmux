import { createTerminalGrant } from './terminal-transport.mjs';

const POLL_INTERVAL = 10_000;
const clock = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

const STAYS_CLOSED = 'The terminal stays closed. Press the button again.';

/** One question to the Mac app about one agent. Returns '' when the grant is open, or the words to show. */
export async function askForTouch(app, grant, { project, team, role }, access) {
  const before = grant.generation;
  const ticket = Array.from(crypto.getRandomValues(new Uint8Array(32)), (byte) => byte.toString(16).padStart(2, '0')).join('');
  const answer = await app.postMessage({ project, team, role, access, ticket }).catch(() => null);
  if (answer?.state === 'cancelled') return 'You cancelled, so this terminal stays closed.';
  if (answer?.state !== 'open') return answer?.text || STAYS_CLOSED;
  if (before !== grant.generation) return 'Terminals were locked meanwhile.';
  try {
    await grant.collect(ticket, project + '/' + team + '/' + role, access);
  } catch (error) {
    return error.message || STAYS_CLOSED;
  }
  return grant.open ? '' : STAYS_CLOSED;
}

export function createTerminalAccess(request, host) {
  const banner = document.createElement('aside');
  banner.className = 'map-terminal-grant';
  banner.setAttribute('aria-label', 'Terminal access');
  banner.hidden = true;
  const status = document.createElement('span');
  status.setAttribute('role', 'status');
  const button = document.createElement('button');
  button.type = 'button';
  button.textContent = 'Lock';
  button.addEventListener('click', (event) => {
    if (!event.isTrusted) return;
    if (standing) turnOff();
    else lock();
  });
  banner.append(status, button);
  host.append(banner);

  const grant = createTerminalGrant(request, (data) => {
    version += 1;
    observe(data);
  });
  let openUntil = null;
  let polling = null;
  let locking = false;
  let locked = () => {};
  let changed = () => {};
  let privateAgent = null;
  let standing = false;
  let sessionRequest = null;
  let question = null;
  let closeIssued = false;
  let pageClosing = null;
  let message = '';
  let version = 0;
  // Only the Mac app has this. The page can ask it for the prompt; the app alone decides and tells the server.
  const app = globalThis.webkit?.messageHandlers?.askTyping;
  const touchApp = globalThis.webkit?.messageHandlers?.askTerminal;
  let touchReady = false;

  function paint() {
    banner.hidden = !standing && !openUntil && !message;
    const owner = grant.open;
    const heading = standing ? 'Typing is on' : !openUntil ? '' : (owner ? 'Map terminals are open until ' :
      'Terminals are open in another tab until ') + clock.format(openUntil * 1000);
    const words = [heading, message].filter(Boolean).join(' · ');
    if (status.textContent !== words) status.textContent = words;
    button.disabled = locking;
    button.hidden = !standing && !openUntil;
    button.textContent = standing ? 'Turn typing off' : 'Lock';
  }

  function observe(data) {
    standing = data.standing === true;
    if (Object.hasOwn(data, 'open_until')) {
      const until = Number.isFinite(data.open_until) && data.open_until > 0 &&
        Number.isFinite(new Date(data.open_until * 1000).getTime()) ? data.open_until : null;
      if (!until && grant.open && !(standing && grant.standing)) {
        grant.forget();
        locked('Terminal access ended.');
      }
      openUntil = until;
    }
    paint();
    changed();
  }

  function ensureStanding(verify = false) {
    if (!standing || locking || grant.challenge) return Promise.resolve(false);
    if (grant.open) return Promise.resolve(true);
    if (sessionRequest) return sessionRequest;
    const before = version;
    sessionRequest = (async () => {
      try {
        if (verify) {
          const data = await request('/state');
          if (before !== version) return grant.open;
          observe(data);
        }
        if (!standing || locking || grant.challenge) return false;
        if (!grant.open) await grant.session();
        return grant.open;
      } catch (error) {
        if (error.status !== 403 || error.code !== 'grant') throw error;
        if (before === version) {
          standing = false;
          paint();
          changed();
        }
        return false;
      } finally {
        sessionRequest = null;
      }
    })();
    return sessionRequest;
  }

  // While a prompt is open the app refuses another question, so a new press waits for the answer to the open one.
  function askApp() {
    question ??= putQuestion().finally(() => { question = null; });
    return question;
  }

  // 'on', 'cancelled' or 'failed'. The right itself never passes through here.
  async function putQuestion() {
    const answer = await app.postMessage(null).catch(() => 'failed');
    if (answer !== 'on') return answer === 'cancelled' ? answer : 'failed';
    version += 1;  // An answer that is on its way may still say that typing is off.
    message = '';
    observe(await request('/state'));
    return standing ? 'on' : 'failed';
  }

  // Whether a key for Touch ID is set up. Without one the app asks as before.
  async function lookForTouch() {
    const answer = await touchApp?.postMessage('state').catch(() => null);
    const isReady = answer?.state === 'ready';
    if (isReady === touchReady) return;
    touchReady = isReady;
    changed();
  }

  // The right of a touch is for one terminal, so it ends with it.
  function endTouch() {
    if (!grant.touch) return;
    version += 1;
    grant.forget();
    openUntil = null;
    paint();
    changed();
  }

  async function refresh(active) {
    const before = version;
    lookForTouch();
    try {
      const data = await request('/state', { signal: active.controller.signal });
      if (active === polling && before === version) {
        privateAgent = typeof data.private_agent === 'string' ? data.private_agent : null;
        observe(data);
        await ensureStanding();
      }
    } catch {
      // A terminal status failure must not affect the rest of the map.
    } finally {
      if (active === polling) active.timer = setTimeout(() => refresh(active), POLL_INTERVAL);
    }
  }

  async function turnOff() {
    if (!standing || locking) return;
    locking = true;
    version += 1;
    grant.forget();
    message = 'Turning typing off…';
    locked(message);
    paint();
    try {
      await request('/off', { body: {} });
      standing = false;
      openUntil = null;
      message = 'Typing is off. To turn it on again, use Settings in the Mac app menu.';
    } catch (error) {
      if (error.code === 'off_unsure') {
        standing = false;
        openUntil = null;
        message = error.message;
      } else message = 'Could not turn typing off.';
    } finally {
      version += 1;
      locking = false;
      paint();
      changed();
    }
  }

  function closePageTerminals() {
    if (closeIssued) return;
    closeIssued = true;
    pageClosing = request('/close', { body: {}, keepalive: true }).catch(() => {});
  }

  async function lock({ keepalive = false } = {}) {
    if (locking) return;
    locking = true;
    version += 1;
    grant.forget();
    message = keepalive ? '' : 'Locking terminal access…';
    locked(message);
    paint();
    try {
      await request('/lock', { body: {}, keepalive });
      openUntil = null;
      message = '';
      if (!keepalive) locked('Terminal access locked.');
    } catch {
      if (!keepalive) {
        message = 'Could not lock terminal access.';
        locked(message);
      }
    } finally {
      version += 1;
      locking = false;
      paint();
    }
  }

  const dialogs = new Set();
  function placeBanner() {
    const visible = [...dialogs].findLast((dialog) => dialog.open && dialog.isConnected);
    const parent = visible ?? host;
    if (banner.parentElement !== parent) parent.prepend(banner);
  }
  const dialogObserver = new MutationObserver(placeBanner);

  return {
    grant,
    get standing() { return standing; },
    get privateAgent() { return privateAgent; },
    onStateChange(listener) { changed = listener; },
    ensureStanding,
    /** A press has to be answered by the person at this Mac, in the app's own prompt. */
    get needsApp() { return Boolean(app) && !standing && !grant.open; },
    get hasApp() { return Boolean(app); },
    askApp,
    /** One touch for one agent, in place of typing into every agent. */
    get needsTouch() { return touchReady && !standing && !grant.open; },
    askTouch: (target, how) => askForTouch(touchApp, grant, target, how),
    endTouch,
    waitForPageClose() { return pageClosing; },
    start() {
      if (polling) return;
      closeIssued = false;
      polling = { controller: new AbortController(), timer: null };
      refresh(polling);
    },
    pause() {
      if (standing) closePageTerminals();
      if (!polling) return;
      polling.controller.abort();
      clearTimeout(polling.timer);
      polling = null;
    },
    pageExit() {
      if (standing) closePageTerminals();
      else if (grant.open) lock({ keepalive: true });
    },
    onLock(listener) { locked = listener; },
    watchDialog(dialog) {
      dialogs.add(dialog);
      dialogObserver.observe(dialog, { attributes: true, attributeFilter: ['open'] });
    },
  };
}
