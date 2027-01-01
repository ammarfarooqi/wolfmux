// Screen contents live only in the <pre> and the current answer.
export const LIVE_NOTE = "This is the agent's screen. It can show anything that is on it, also secrets.";

const PAUSE = 1000;
const SELECTION_DELAY = 300;
const WATCH_LIMIT = 10 * 60 * 1000;
const HIDE_KEY = 'wolfmux-hide-agent-screens';
const WORDS = {
  limit: 'The screen paused after 10 minutes.',
  gone: 'This agent’s screen is no longer there.',
  unavailable: 'The live screen is not available right now.',
};

function failureReason(error) {
  if (error?.status === 503) return 'busy';
  if (error?.status === 404) return 'gone';
  if (error?.status === 403 && error.why === 'private') return 'private';
  return 'unavailable';
}

function isPicture(answer, agent) {
  return answer?.agent === agent && Array.isArray(answer.lines)
    && answer.lines.every((line) => typeof line === 'string');
}

function pictureTime({ at, cut }) {
  const time = new Date(at);
  const taken = Number.isNaN(time.getTime()) ? 'Time of the picture not known' : 'Picture from ' + time.toLocaleTimeString();
  return cut ? taken + ' · Part of the screen is missing.' : taken;
}

export function createLiveView(requestLive, doc = document, onState = () => {}) {
  let agent = null;
  let visible = false;
  let session = null;
  let deadline = 0;
  let reason = null;
  let optedOut = false;
  let singleControl = false;
  try {
    optedOut = doc.defaultView?.sessionStorage.getItem(HIDE_KEY) === 'yes';
  } catch {
    // The setting still lasts for this page if browser storage is disabled.
  }

  function element(tag, className, text = '') {
    const created = doc.createElement(tag);
    created.className = className;
    created.textContent = text;
    return created;
  }

  const section = element('div', 'bay-live');
  const controls = element('div', 'bay-live-controls');
  const resume = element('button', 'bay-live-button', 'Keep watching');
  const hide = element('button', 'bay-live-button', 'Hide screen');
  const status = element('div', 'bay-live-status');
  const time = element('div', 'bay-live-time');
  const screen = element('pre', 'bay-live-screen');
  resume.type = hide.type = 'button';
  status.setAttribute('role', 'status');
  screen.setAttribute('tabindex', '0');
  screen.setAttribute('aria-label', 'Agent screen');
  screen.setAttribute('dir', 'ltr');
  screen.setAttribute('translate', 'no');
  controls.append(resume, hide);
  section.append(screen, status, time);

  function say(state, words = '') {
    section.dataset.state = state;
    if (status.textContent !== words) status.textContent = words;
    paintControls(state);
  }

  function paintControls(state) {
    resume.hidden = !['hidden', 'idle', 'limit', 'unavailable'].includes(state);
    hide.hidden = state === 'hidden' || state === 'private' || (singleControl && !resume.hidden);
    resume.textContent = singleControl || optedOut || state === 'idle' ? 'Show screen' : 'Keep watching';
    if (!singleControl) return;
    if (doc.activeElement === resume && resume.hidden && !hide.hidden) hide.focus({ preventScroll: true });
    if (doc.activeElement === hide && hide.hidden && !resume.hidden) resume.focus({ preventScroll: true });
  }

  function clearPicture() {
    screen.textContent = '';
    screen.hidden = true;
    time.textContent = '';
    time.hidden = true;
  }

  function stop() {
    if (session) {
      clearTimeout(session.timer);
      clearTimeout(session.limit);
      session.controller.abort();
      session = null;
    }
    clearPicture();
  }

  function show(answer) {
    const pinned = screen.hidden || screen.scrollHeight - screen.clientHeight - screen.scrollTop <= 4;
    const top = screen.scrollTop;
    const lines = answer.lines.join('\n');
    if (screen.textContent !== lines) screen.textContent = lines;
    screen.hidden = false;
    screen.scrollTop = pinned ? screen.scrollHeight : top;
    time.textContent = pictureTime(answer);
    time.hidden = false;
    say('live');
    onState('live');
  }

  function end(why) {
    stop();
    reason = why;
    say(why, WORDS[why]);
    onState(why);
  }

  async function ask(current) {
    let answer;
    let failure;
    try {
      answer = await requestLive(current.agent, current.controller.signal);
    } catch (error) {
      failure = failureReason(error);
    }
    if (session !== current) return;
    if (Date.now() >= deadline) return end('limit');
    if (!failure && !isPicture(answer, current.agent)) failure = 'unavailable';
    if (failure && failure !== 'busy') return end(failure);
    if (failure) {
      clearPicture();
      say('busy', 'Waiting for the screen…');
    } else show(answer);
    current.timer = setTimeout(() => ask(current), PAUSE);
  }

  function sync() {
    if (!agent || !visible || !requestLive) {
      stop();
      return;
    }
    if (reason === 'private') return;
    if (optedOut) {
      say('hidden', 'Screen hidden.');
      return;
    }
    if (reason || !deadline) {
      say(reason ?? 'idle', WORDS[reason]);
      return;
    }
    if (session) return;
    const remaining = deadline - Date.now();
    if (remaining <= 0) return end('limit');
    const current = {
      agent, controller: new AbortController(),
      limit: setTimeout(() => end('limit'), remaining),
    };
    session = current;
    say('connecting', 'Connecting to the screen…');
    current.timer = setTimeout(() => ask(current), SELECTION_DELAY);
  }

  function choose(id) {
    if (!id || id !== agent || !visible || optedOut || reason === 'private') return;
    stop();
    reason = null;
    deadline = Date.now() + WATCH_LIMIT;
    onState('idle');
    sync();
  }

  function setOptOut(value) {
    optedOut = value;
    try {
      doc.defaultView?.sessionStorage.setItem(HIDE_KEY, value ? 'yes' : 'no');
    } catch {
      // A browser can disallow storage.
    }
  }

  function enableScreen(event) {
    if (!event.isTrusted) return false;
    setOptOut(false);
    return true;
  }
  resume.addEventListener('click', (event) => {
    if (enableScreen(event)) choose(agent);
  });
  function hideScreen(event) {
    if (!event.isTrusted) return;
    setOptOut(true);
    deadline = 0;
    stop();
    sync();
    onState('hidden');
  }
  hide.addEventListener('click', hideScreen);

  clearPicture();
  say('idle');

  return {
    section, controls, screen, resume, hide, hideScreen, enableScreen, choose,
    isHiddenByChoice: () => optedOut,
    useSingleControl(value) {
      if (singleControl === value) return;
      singleControl = value;
      paintControls(section.dataset.state);
    },
    follow(next, isVisible) {
      if (next === agent && visible === isVisible) return;
      if (next !== agent) {
        stop();
        agent = next;
        deadline = 0;
        reason = null;
        onState('idle');
      }
      visible = isVisible;
      sync();
    },
    dispose() {
      agent = null;
      visible = false;
      deadline = 0;
      stop();
    },
  };
}
