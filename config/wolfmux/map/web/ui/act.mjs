// A write from the Map: the page names the act, the app asks teamctl, shows its own sheet and takes the finger.
// The page gets one word back. Contract: docs/design/map-act.md. In a plain browser nothing here can act.
const WORDS = new Set(['done', 'partly', 'failed', 'running', 'unknown', 'refused', 'cancelled', 'busy', 'off']);
const REFRESH_MS = 30000;

const bridge = () => globalThis.webkit?.messageHandlers?.mapAct;
let on = new Set();
let readAt = -Infinity;
let reading = null;

/** Asks the app which acts can be used now. Without the app, or with an answer that is not a list: none. */
export function refreshActs() {
  const app = bridge();
  if (!app) {
    on = new Set();
    return Promise.resolve();
  }
  reading ??= Promise.resolve()
    .then(() => app.postMessage('on'))
    .then((list) => { on = new Set(Array.isArray(list) ? list.filter((name) => typeof name === 'string') : []); })
    .catch(() => { on = new Set(); })
    .finally(() => {
      readAt = Date.now();
      reading = null;
    });
  return reading;
}

/** Whether to draw a button for this act. False in a plain browser, while it is off, and until the app has answered. */
export function canAct(name) {
  if (!bridge()) return false;
  if (Date.now() - readAt > REFRESH_MS) refreshActs();
  return on.has(name);
}

/**
 * Opens the app's sheet for one act.
 * @param {{act: string, project: string|null, team: string, wish: object}} request
 * @returns {Promise<string>} one of WORDS; the new state comes from the page's normal source
 */
export async function act({ act: name, project, team, wish }) {
  const app = bridge();
  if (!app) return 'off';
  try {
    const word = await app.postMessage({ act: name, project, team, wish });
    return WORDS.has(word) ? word : 'unknown';
  } catch {
    return 'unknown';
  }
}
