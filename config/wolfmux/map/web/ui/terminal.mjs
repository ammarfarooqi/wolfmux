import { openTerminalRenderer } from './terminal-renderer.mjs';
import { canPasteWithoutQuestion, cleanTerminalPaste, createTerminalInput,
  readTerminalOutput, terminalSize } from './terminal-transport.mjs';

const APPROVAL_INTERVAL = 1000;
const OUTPUT_RETRY_INTERVAL = 1000;
const PICTURE_LIMIT = 10_000;
const REFUSAL_NOTICE_TIME = 6000;
const APP_ANSWERS = {
  cancelled: 'You cancelled, so this screen stays locked. Press again to open it.',
  failed: 'This screen stays locked: typing was not turned on. Press again, or turn on “Let me type into agents” in Settings (⌘,).',
};
const TYPE_NOTE = "You are typing in this agent's real pane. tmux shortcuts do not work here.";
const READ_NOTE = 'You can only read this terminal. Typing needs a touch of its own.';
const GRANT_ENDS = new Set(['locked', 'idle', 'expired', 'map_ended']);

export function createTerminalView(access, onPhase = () => {}, hideScreen, onCancel) {
  if (!access) return null;
  const { grant } = access;
  let target = null;
  let visible = false;
  let current = null;
  let closing = Promise.resolve();
  let opening = Promise.resolve();
  let pasteText = '';

  function node(tag, name, text = '') {
    const element = document.createElement(tag);
    if (name) element.className = 'bay-terminal-' + name;
    element.textContent = text;
    return element;
  }

  function button(text, action) {
    const element = node('button', 'button', text);
    element.type = 'button';
    element.addEventListener('click', action);
    return element;
  }

  const section = node('section', 'section');
  const pane = node('div', 'pane');
  pane.setAttribute('role', 'group');
  pane.setAttribute('aria-label', 'Terminal controls');
  const large = node('dialog', 'large');
  large.setAttribute('aria-label', 'Large terminal');
  const layout = node('div', 'layout');
  const header = node('div', 'header');
  const toolbar = node('div', 'toolbar');
  const title = node('strong', 'name');
  const enlarge = button('Large mode', () => setLarge(!large.open));
  enlarge.setAttribute('aria-keyshortcuts', 'Meta+Shift+Enter');
  enlarge.title = 'Command+Shift+Return';
  const hideLarge = button('Hide screen', hideScreen);
  hideLarge.hidden = true;
  const typeToo = button('Type with Touch ID', (event) => start(event, focusVersion, 'type'));
  toolbar.append(title, hideLarge, typeToo, enlarge);
  const warning = node('p', 'note', TYPE_NOTE);
  const shared = node('p', 'note', 'Also open in your own terminal: both show the same view.');
  const widthHint = node('p', 'note');
  header.append(widthHint, toolbar, warning, shared);
  const status = node('p', 'status');
  status.setAttribute('role', 'status');
  const overlay = node('div', 'unlock');
  overlay.setAttribute('role', 'group');
  overlay.setAttribute('aria-label', 'Unlock terminal');
  overlay.tabIndex = -1;
  const overlayHeader = node('div', 'unlock-header');
  const overlayTitle = node('strong', 'unlock-title');
  const cancelUnlock = button('Cancel', cancelOverlay);
  overlayHeader.append(overlayTitle, cancelUnlock);
  const notice = node('p', 'status');
  notice.setAttribute('role', 'status');
  const ask = node('div', 'ask');
  const code = node('strong', 'code');
  const command = node('code', 'command');
  const copyStatus = node('span', 'copy-status');
  copyStatus.setAttribute('role', 'status');
  const copy = button('Copy command', async () => {
    const line = grant.challenge?.command;
    if (!line) return;
    try {
      await navigator.clipboard.writeText(line);
      copyStatus.textContent = 'Copied.';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(command);
      window.getSelection()?.removeAllRanges();
      window.getSelection()?.addRange(range);
      copyStatus.textContent = 'Command selected. Copy it with your keyboard.';
    }
  });
  const codeLine = node('p', 'note', 'Open a new Terminal window. Paste the command and press Return. To check the terminal, type this code: ');
  codeLine.append(code);
  ask.append(codeLine, command, copy, copyStatus);
  const reconnect = button('Reconnect', (event) => start(event));
  overlay.append(overlayHeader, status, ask, reconnect);
  const paste = node('div', 'paste');
  paste.setAttribute('role', 'group');
  paste.setAttribute('aria-label', 'Confirm multiline paste');
  const pastePrompt = node('span', 'paste-text');
  const acceptPaste = button('Paste lines', () => sendPaste());
  const cancelPaste = button('Cancel', () => dismissPaste(true));
  paste.append(pastePrompt, acceptPaste, cancelPaste);
  paste.hidden = true;
  const viewport = node('div', 'viewport');
  const screen = node('div', 'screen');
  screen.setAttribute('translate', 'no');
  viewport.append(screen);
  layout.append(header, overlay, notice, paste, viewport);
  pane.append(layout);
  section.append(pane, large);
  access.watchDialog(large);
  const focusWatch = new AbortController();
  let focusVersion = 0;
  document.addEventListener('focusin', (event) => {
    if (!overlay.contains(event.target)) focusVersion += 1;
  }, { capture: true, signal: focusWatch.signal });

  function mayTakeFocus(attempt) {
    return attempt.focusVersion === focusVersion &&
      (!attempt.resuming || (attempt.resumeFocus && document.activeElement === document.body));
  }

  function focusPrompt(attempt) {
    if (mayTakeFocus(attempt)) overlay.focus({ preventScroll: true });
  }

  function show(phase, words = '') {
    layout.dataset.state = phase;
    layout.toggleAttribute('data-shared', phase === 'live' && current?.shared === true);
    header.hidden = phase !== 'live';
    warning.textContent = current?.touch === 'read' ? READ_NOTE : TYPE_NOTE;
    typeToo.hidden = current?.touch !== 'read';
    shared.hidden = phase !== 'live' || !current?.shared;
    overlay.hidden = ['idle', 'live', 'press', 'resuming', 'asking'].includes(phase) ||
      ((current?.quietOpen || current?.touch) && ['requesting', 'opening'].includes(phase));
    status.textContent = overlay.hidden ? '' : words;
    status.hidden = !status.textContent;
    overlayTitle.textContent = grant.open && !current?.useCode ? 'Agent terminal' : 'Typing needs an unlock.';
    ask.hidden = phase !== 'asked';
    reconnect.hidden = phase !== 'ended';
    viewport.hidden = phase !== 'live' && phase !== 'opening';
    if (phase !== 'live') {
      notice.textContent = '';
      viewport.removeAttribute('data-horizontal-overflow');
      widthHint.hidden = true;
    }
    onPhase(phase, words);
  }

  function cancelOverlay(event) {
    if (!event.isTrusted) return;
    event.preventDefault();
    event.stopPropagation();
    cancel();
    onCancel?.();
  }
  overlay.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') cancelOverlay(event);
  });

  function tell(words) {
    if (notice.textContent === words) return;
    notice.textContent = words;
    if (current?.live && current.renderer.focused()) fitViewport(current);
  }

  function reportRefusal(attempt, words) {
    if (attempt !== current) return;
    clearTimeout(attempt.refusalTimer);
    tell(words);
    attempt.refusalTimer = setTimeout(() => {
      attempt.refusalTimer = null;
      if (attempt === current && notice.textContent === words) tell('');
    }, REFUSAL_NOTICE_TIME);
  }


  function fitViewport(attempt) {
    if (attempt !== current || !attempt.live || !visible) return;
    const visual = window.visualViewport;
    const height = visual?.height ?? window.innerHeight;
    const top = visual?.offsetTop ?? 0;
    const covered = Math.max(0, window.innerHeight - height - top);
    attempt.drawer.toggleAttribute('data-terminal-keyboard', covered > 50 && visual?.scale === 1);
    attempt.drawer.style.setProperty('--bay-terminal-covered', covered + 'px');
    attempt.drawer.style.setProperty('--bay-terminal-visible', height + 'px');
    large.style.setProperty('--bay-terminal-visible', height + 'px');
    large.style.setProperty('--bay-terminal-top', top + 'px');
    const wide = attempt.renderer.fitWidth(attempt.shared);
    viewport.toggleAttribute('data-horizontal-overflow', wide);
    const widthMessage = large.open ? 'Scroll sideways to see the full width' : 'Open large to see the full width';
    if (widthHint.textContent !== widthMessage) widthHint.textContent = widthMessage;
    widthHint.hidden = !wide;
    const room = attempt.scroll.clientHeight - header.offsetHeight - notice.offsetHeight - paste.offsetHeight - 24;
    viewport.style.maxHeight = large.open ? '' : Math.max(92, room) + 'px';
    viewport.scrollTop = viewport.scrollHeight;
    if (!large.open && attempt.renderer.focused()) viewport.scrollIntoView({ block: 'end', inline: 'nearest' });
    requestSize(attempt);
  }

  function focusTerminal() {
    if (!current?.renderer) return;
    current.renderer.focus();
    fitViewport(current);
  }

  function setLarge(next, restore = true) {
    if (next === large.open || (next && layout.dataset.state !== 'live')) return;
    if (next) {
      large.append(layout);
      large.showModal();
    } else {
      large.close();
      pane.append(layout);
    }
    enlarge.textContent = next ? 'Back to panel' : 'Large mode';
    hideLarge.hidden = !next || !hideScreen;
    if (restore) focusTerminal();
  }

  large.addEventListener('cancel', (event) => event.preventDefault());
  layout.addEventListener('keydown', (event) => {
    if (!event.metaKey || !event.shiftKey || event.key !== 'Enter') return;
    event.preventDefault();
    event.stopPropagation();
    setLarge(!large.open);
  }, true);

  function dismissPaste(focus) {
    pasteText = '';
    paste.hidden = true;
    if (focus) focusTerminal();
  }

  function sendPaste() {
    const value = pasteText;
    dismissPaste(true);
    if (current?.live && value) current.input.write(current.renderer.pasteText(value));
  }

  function receivePaste(attempt, text) {
    if (attempt !== current || !attempt.live || attempt.touch === 'read') return;
    const clean = cleanTerminalPaste(text);
    if (!clean) return;
    if (canPasteWithoutQuestion(clean, attempt.renderer.bracketed())) {
      attempt.input.write(attempt.renderer.pasteText(clean));
      return;
    }
    pasteText = clean;
    pastePrompt.textContent = 'Paste ' + clean.split('\n').length + ' lines into this pane?';
    paste.hidden = false;
    acceptPaste.focus();
  }

  function sessionCall(attempt, action, options) {
    return grant.call('/' + encodeURIComponent(attempt.id) + '/' + action, options);
  }

  function clearRenderer(attempt) {
    attempt.renderer?.dispose();
    attempt.renderer = null;
    screen.replaceChildren();
  }

  function leave(close = true) {
    const previous = current;
    current = null;
    dismissPaste(false);
    setLarge(false, false);
    if (!previous) return;
    clearTimeout(previous.timer);
    clearTimeout(previous.pictureTimer);
    clearTimeout(previous.refusalTimer);
    previous.observer?.disconnect();
    previous.drawer?.removeAttribute('data-terminal-keyboard');
    previous.drawer?.style.removeProperty('--bay-terminal-covered');
    previous.drawer?.style.removeProperty('--bay-terminal-visible');
    viewport.style.removeProperty('max-height');
    previous.input?.close();
    previous.controller.abort();
    clearRenderer(previous);
    if (close && previous.id && grant.open) {
      closing = sessionCall(previous, 'close', { body: {} }).catch(() => {});
    }
    if (previous.touch) access.endTouch();
  }

  function end(attempt, words, close = true, press = attempt.standingRight || Boolean(attempt.touch)) {
    if (attempt !== current) return;
    const restoreFocus = press && (attempt.live ? attempt.renderer?.focused() : mayTakeFocus(attempt));
    leave(close);
    show(press ? 'press' : 'ended', words || 'The terminal ended.');
    if (restoreFocus) onCancel?.();
  }

  access.onLock((words) => {
    const hadAttempt = Boolean(current);
    const hadStanding = current?.standingRight || current?.touch;
    leave(false);
    show(hadStanding ? 'press' : hadAttempt ? 'ended' : 'idle', hadAttempt ? words : '');
  });

  function sendFocus(attempt, focused) {
    if (attempt !== current || !attempt.id || attempt.touch === 'read') return;
    attempt.focus = visible && focused;
    if (attempt.focusing || attempt.sentFocus === attempt.focus) return;
    const wanted = attempt.focus;
    attempt.focusing = true;
    sessionCall(attempt, 'focus', { body: { focused: wanted }, signal: attempt.signal })
      .catch((error) => { if (error.code === 'grant') end(attempt, 'Terminal access ended.'); })
      .finally(() => {
        attempt.sentFocus = wanted;
        attempt.focusing = false;
        if (attempt.focus !== wanted) sendFocus(attempt, attempt.focus);
      });
  }

  function requestSize(attempt) {
    if (attempt !== current || !attempt.live || !visible || attempt.shared || attempt.resizing) return;
    const size = terminalSize(attempt.renderer.measure());
    if (size.cols === attempt.size.cols && size.rows === attempt.size.rows) return;
    attempt.size = size;
    attempt.resizing = true;
    sessionCall(attempt, 'resize', { body: size, signal: attempt.signal })
      .catch((error) => {
        if (attempt !== current) return;
        if (error.code === 'grant') end(attempt, 'Terminal access ended.');
        else tell('The pane could not be resized.');
      }).finally(() => {
        attempt.resizing = false;
        requestSize(attempt);
      });
  }

  async function attachRenderer(attempt) {
    const renderer = await openTerminalRenderer(screen, {
      key(value) { if (attempt === current && attempt.live && attempt.touch !== 'read') attempt.input.write(value); },
      paste(text) { receivePaste(attempt, text); },
      focus(focused) { sendFocus(attempt, focused); },
    }, attempt.signal);
    if (attempt !== current) renderer.dispose();
    else attempt.renderer = renderer;
    attempt.signal.throwIfAborted();
  }

  async function attach(attempt) {
    show('opening', 'Opening terminal…');
    await attachRenderer(attempt);
    await closing;
    await opening;
    await access.waitForPageClose();
    if (attempt !== current) return;
    attempt.size = terminalSize(attempt.renderer.measure());
    const { project, team, role } = attempt.target;
    const open = () => {
      attempt.standingRight = grant.standing;
      const own = grant.bound();
      const pending = grant.call('/open', { body: { project, team, role, ...attempt.size } });
      opening = pending.then((answer) => {
        if (attempt !== current && answer?.id && (grant.open || attempt.touch)) {
          return own('/' + encodeURIComponent(answer.id) + '/close', { body: {} }).catch(() => {});
        }
      }, () => {});
      return pending;
    };
    let answer;
    try {
      answer = await open();
    } catch (error) {
      if (error.code !== 'grant' || !attempt.standingRight || attempt !== current || !await access.ensureStanding(true)) throw error;
      if (attempt !== current) return;
      answer = await open();
    }
    if (attempt !== current) return;
    if (typeof answer.id !== 'string' || !answer.id) throw new Error('The terminal did not open.');
    attempt.id = answer.id;
    attempt.shared = answer.shared;
    attempt.input = createTerminalInput(async (body) => {
      if (!attempt.live) throw Object.assign(new Error('Click the screen and type again.'), { status: 403, code: 'person' });
      const inPanel = !large.open;
      await sessionCall(attempt, 'in', { body, signal: attempt.signal });
      if (attempt === current && attempt.live && inPanel && !large.open) {
        layout.dispatchEvent(new Event('map-terminal-input', { bubbles: true }));
      }
      if (attempt === current && !attempt.refusalTimer) tell('');
    }, {
      failed: (error) => {
        end(attempt, error.message || 'The terminal connection was lost.');
        if (attempt.standingRight && error.code === 'grant') access.ensureStanding(true).catch(() => {});
      },
      refused: (error) => reportRefusal(attempt, error.message),
    });
    attempt.scroll = section.closest('.bay-scroll');
    attempt.drawer = attempt.scroll.parentElement;
    const fit = () => fitViewport(attempt);
    attempt.observer = new ResizeObserver(fit);
    attempt.observer.observe(viewport);
    attempt.observer.observe(attempt.scroll);
    window.visualViewport?.addEventListener('resize', fit, { signal: attempt.signal });
    title.textContent = 'Terminal · ' + attempt.target.role;
    sendFocus(attempt, false);
    await receiveOutput(attempt);
  }

  async function readOutput(attempt) {
    attempt.pictureTimer = setTimeout(() => end(attempt, 'The terminal did not send its first picture.'), PICTURE_LIMIT);
    const stream = await sessionCall(attempt, 'out', { stream: true, signal: attempt.signal });
    if (attempt !== current) {
      await stream.cancel().catch(() => {});
      return null;
    }
    if (!attempt.renderer) {
      show('opening', 'Opening terminal…');
      await attachRenderer(attempt);
    }
    const renderer = attempt.renderer;
    return readTerminalOutput(stream, {
      write(bytes) { if (attempt === current) renderer.write(bytes); },
      draw(size) {
        if (attempt !== current) return;
        renderer.draw(size);
        const changed = attempt.shared !== size.shared;
        const columnsChanged = attempt.cols !== size.cols;
        attempt.shared = size.shared;
        attempt.cols = size.cols;
        if (attempt.live && changed) show('live');
        if (attempt.live && (changed || columnsChanged || size.reset)) fitViewport(attempt);
      },
      picture() {
        if (attempt !== current) return;
        renderer.pictureReady();
        if (attempt.live) return;
        clearTimeout(attempt.pictureTimer);
        attempt.live = true;
        const shouldFocus = mayTakeFocus(attempt);
        attempt.resuming = false;
        show('live');
        if (visible) {
          if (document.hasFocus() && shouldFocus) renderer.focus();
          else attempt.focusOnReturn = shouldFocus && attempt.askedApp;
          fitViewport(attempt);
        }
      },
    });
  }

  async function receiveOutput(attempt) {
    while (attempt === current) {
      let final;
      try {
        final = await readOutput(attempt);
      } catch (error) {
        if (attempt !== current) return;
        const interrupted = error.code === 'person' || error.name === 'TypeError' || error.name === 'NetworkError' ||
          error.message === 'The terminal output was cut short.';
        if (!attempt.standingRight || !interrupted) {
          const press = attempt.standingRight && (error.status === 404 || error.code === 'grant');
          if (!press) throw error;
          end(attempt, 'Press the screen to type.', false, true);
          if (error.code === 'grant') access.ensureStanding(true).catch(() => {});
          return;
        }
      } finally {
        clearTimeout(attempt.pictureTimer);
      }
      if (attempt !== current) return;
      if (final || !attempt.standingRight) {
        const standingIdle = attempt.standingRight && final?.reason === 'idle';
        if (GRANT_ENDS.has(final?.reason) && !standingIdle) grant.forget();
        end(attempt, standingIdle ? 'Press the screen to type.' : final?.text || 'The terminal connection ended.', !final);
        return;
      }
      if (!attempt.resuming) {
        attempt.resumeFocus = attempt.renderer?.focused();
        attempt.focusVersion = focusVersion;
      }
      attempt.resuming = true;
      attempt.live = false;
      attempt.input.discardPending();
      sendFocus(attempt, false);
      setLarge(false, false);
      clearRenderer(attempt);
      show('resuming', 'Waiting for the terminal…');
      await new Promise((resolve) => setTimeout(resolve, OUTPUT_RETRY_INTERVAL));
    }
  }

  async function advance(attempt, check = false) {
    if (!visible || attempt !== current || attempt.busy || attempt.id) return;
    attempt.busy = true;
    try {
      if (attempt.touch && !grant.open) {
        show('asking', 'Answer the question of Wolfmux Map, then touch the sensor.');
        attempt.askedApp = true;
        const refusal = await access.askTouch(attempt.target, attempt.touch);
        if (attempt !== current) {
          access.endTouch();
          return;
        }
        if (refusal) {
          end(attempt, refusal, false, true);
          return;
        }
      }
      if (attempt.quietOpen && !grant.open) {
        let available = await access.ensureStanding(true);
        if (attempt !== current) return;
        if (!available && access.hasApp) {
          show('asking', 'Answer the prompt of Wolfmux Map: Touch ID or your Mac password.');
          attempt.askedApp = true;
          const answer = await access.askApp();
          if (attempt !== current) return;
          if (answer !== 'on') {
            end(attempt, APP_ANSWERS[answer], false, true);
            return;
          }
          show('requesting', 'Opening terminal…');
          available = await access.ensureStanding(true);
          if (attempt !== current) return;
        }
        if (!available) askOnScreen(attempt);
      }
      if (!grant.open || (attempt.useCode && grant.standing)) {
        if (!grant.challenge) await grant.ask(attempt.signal);
        else if (check) await grant.check(attempt.signal);
      }
      if (attempt !== current) return;
      if (grant.open && !(attempt.useCode && grant.standing)) {
        if (visible) await attach(attempt);
      } else if (grant.challenge) {
        code.textContent = grant.challenge.code;
        if (command.textContent !== grant.challenge.command) copyStatus.textContent = '';
        command.textContent = grant.challenge.command;
        show('asked', 'Waiting for unlock…');
        if (visible) attempt.timer = setTimeout(() => advance(attempt, true), APPROVAL_INTERVAL);
      } else end(attempt, 'The terminal request expired. Reconnect to try again.', false);
    } catch (error) {
      if (attempt !== current || attempt.signal.aborted) return;
      if (error.code === 'notice') grant.forget();
      if (error.code === 'unlock' && attempt.quietOpen && !attempt.id) {
        clearRenderer(attempt);
        askOnScreen(attempt);
        attempt.timer = setTimeout(() => advance(attempt), 0);
      } else {
        end(attempt, error.message || 'The terminal could not connect.', true, attempt.quietOpen || Boolean(attempt.touch));
      }
    } finally {
      attempt.busy = false;
    }
  }

  function askOnScreen(attempt) {
    attempt.quietOpen = false;
    attempt.useCode = true;
    show('requesting', 'Getting terminal access…');
    focusPrompt(attempt);
  }

  /** `how`: 'read' or 'type' with one touch for this agent, where the app can ask for one. */
  function start(event, focusAtPress = focusVersion, how = null) {
    if (!event?.isTrusted || !target || !visible) return;
    leave();
    const controller = new AbortController();
    const touch = how && access.needsTouch ? how : null;
    current = { target, controller, signal: controller.signal, touch,
      quietOpen: !touch && (access.standing || access.needsApp), focusVersion: focusAtPress };
    show('requesting', grant.open ? 'Opening terminal…' : 'Getting terminal access…');
    if (!current.quietOpen && !touch) focusPrompt(current);
    advance(current);
  }

  function cancel() {
    leave();
    show('idle');
  }

  show('idle');

  return {
    section,
    start,
    get focusVersion() { return focusVersion; },
    follow(agent, isVisible) {
      const next = agent?.id ?? null;
      const changed = next !== (target?.id ?? null);
      const becameHidden = visible && !isVisible;
      target = agent;
      visible = isVisible;
      if (changed || becameHidden) {
        leave();
        show('idle');
      }
    },
    focusChanged() {
      // The app's prompt took the window's focus, and the screen was open before the window came back.
      if (current?.focusOnReturn && document.hasFocus()) {
        current.focusOnReturn = false;
        if (current.live && visible && mayTakeFocus(current)) current.renderer.focus();
      }
      if (current?.id) sendFocus(current, current.renderer?.focused() === true && document.hasFocus());
    },
    cancel,
    dispose() {
      focusWatch.abort();
      cancel();
    },
  };
}
