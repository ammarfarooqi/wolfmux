import { createLiveView, LIVE_NOTE } from './live-view.mjs';
import { createTerminalView } from './terminal.mjs';

export function createAgentPane(requestLive, terminalAccess, chat) {
  const section = document.createElement('section');
  section.className = 'bay-agent-pane';
  section.setAttribute('aria-label', 'Agent pane');

  const warning = document.createElement('p');
  warning.className = 'bay-live-note';
  const stage = document.createElement('div');
  stage.className = 'bay-agent-stage';
  const hint = document.createElement('p');
  hint.className = 'bay-agent-screen-hint';
  hint.id = 'bay-agent-screen-hint';
  const terminalStatus = document.createElement('p');
  terminalStatus.className = 'bay-terminal-status';
  terminalStatus.setAttribute('role', 'status');
  const privateButton = document.createElement('button');
  privateButton.type = 'button';
  privateButton.className = 'bay-agent-screen-button';
  const locked = document.createElement('div');
  locked.className = 'bay-agent-screen-placeholder';
  const agreement = document.createElement('p');
  agreement.className = 'bay-agent-screen-agreement';
  agreement.id = 'bay-agent-screen-agreement';
  agreement.textContent = 'This lets you type into every agent in this app, until you turn typing off.';
  locked.append(privateButton);
  const refusal = document.createElement('p');
  refusal.className = 'bay-agent-screen-refusal';
  refusal.textContent = 'This lead has private memory, so the map does not show its screen.';
  const notes = document.createElement('details');
  notes.className = 'bay-agent-notes';
  const summary = document.createElement('summary');
  summary.textContent = 'Send a note';
  notes.append(summary);
  if (chat) notes.append(chat.section);

  let target = null;
  let receiver = null;
  let visible = false;
  let terminalPhase = 'idle';
  let keepOpenNotes = false;
  let privateScreen = false;
  let canType = !requestLive;
  let picturePress;
  let live;
  let terminal;

  function syncNotes() {
    chat?.follow(receiver, visible && !notes.hidden && notes.open);
  }

  function canOpenPrivate() {
    return privateScreen && !!target && terminalAccess?.privateAgent === target.id;
  }

  const canPress = () => terminalPhase === 'idle' || terminalPhase === 'press';
  const usesTerminalPicture = () => terminalPhase === 'live' || terminalPhase === 'resuming';
  const waitingForPress = () => terminalPhase === 'press' && !privateScreen && live.screen.hidden && !live.isHiddenByChoice();

  function paint() {
    if (!live) return;
    const privateAvailable = canOpenPrivate();
    const unlocked = terminalAccess?.grant.open || terminalAccess?.standing;
    const asksApp = Boolean(terminalAccess?.needsApp);
    section.dataset.private = String(privateScreen);
    stage.dataset.phase = terminalPhase;
    warning.textContent = privateAvailable ? 'This screen can show private memory.' : LIVE_NOTE;
    warning.hidden = (privateScreen && !privateAvailable) || !requestLive;
    refusal.hidden = !privateScreen || privateAvailable;
    live.controls.hidden = privateScreen || !requestLive;
    live.section.hidden = privateScreen || usesTerminalPicture() || !requestLive;
    if (terminal) terminal.section.hidden = canPress() || terminalPhase === 'asking';
    hint.hidden = !terminal || !canType || privateScreen || !canPress() || live.isHiddenByChoice();
    hint.textContent = unlocked ? 'Click or type here' :
      asksApp ? 'Click or press Return to open with Touch ID or password' : 'Click or type here to unlock';
    locked.hidden = (!privateAvailable && !waitingForPress()) || usesTerminalPicture();
    privateButton.textContent = asksApp ? 'Open with Touch ID or password' : privateAvailable ?
      (unlocked ? 'Open private screen' : 'Unlock to open private screen') : 'Press to type';
    privateButton.setAttribute('aria-disabled', String(!canPress()));
    agreement.hidden = !asksApp || (locked.hidden && hint.hidden);
    if (agreement.hidden) privateButton.removeAttribute('aria-describedby');
    else privateButton.setAttribute('aria-describedby', agreement.id);
    (locked.hidden ? stage : locked).append(agreement);
    notes.hidden = !chat || (usesTerminalPicture() && !keepOpenNotes);
    summary.hidden = privateScreen;
    if (privateScreen) notes.open = true;
    syncNotes();
  }

  function followScreen() {
    live?.follow(target?.id ?? null, visible && !usesTerminalPicture());
  }

  function followTerminal() {
    const allowed = (!privateScreen || canOpenPrivate()) && !live.isHiddenByChoice();
    terminal?.follow(allowed ? target : null, visible && allowed);
  }

  function restoreSurfaceFocus() {
    const surface = !locked.hidden ? privateButton : live.screen.hidden ? live.resume : live.screen;
    surface.focus({ preventScroll: true });
  }

  function startFromPicture(event, focusAtPress) {
    if (!event.isTrusted || !visible || privateScreen || live.isHiddenByChoice() || !canPress()) return;
    terminal?.start(event, focusAtPress);
  }

  live = createLiveView(requestLive, document, (state) => {
    if (['private', 'hidden', 'gone'].includes(state)) clearTimeout(picturePress);
    privateScreen = state === 'private';
    canType = !requestLive || state === 'live';
    followTerminal();
    paint();
  });
  terminal = createTerminalView(terminalAccess, (phase, words) => {
    const hadTerminalPicture = usesTerminalPicture();
    terminalPhase = phase;
    if (!usesTerminalPicture()) keepOpenNotes = false;
    else if (!hadTerminalPicture) keepOpenNotes = notes.open && notes.contains(document.activeElement);
    terminalStatus.textContent = ['press', 'resuming', 'asking'].includes(phase) ? words : '';
    terminalStatus.hidden = !terminalStatus.textContent;
    if (phase !== 'idle') clearTimeout(picturePress);
    followScreen();
    paint();
  }, live.hideScreen, restoreSurfaceFocus);
  let wasStanding = Boolean(terminalAccess?.standing);
  terminalAccess?.onStateChange?.(() => {
    if (terminalAccess.standing && !wasStanding && terminalPhase === 'press') {
      terminalStatus.textContent = '';  // "Stays locked" is no longer true: it was turned on in the settings.
      terminalStatus.hidden = true;
    }
    wasStanding = terminalAccess.standing;
    followTerminal();
    paint();
  });
  live.screen.setAttribute('aria-describedby', hint.id);
  live.screen.addEventListener('click', (event) => {
    clearTimeout(picturePress);
    if (!canType || !event.isTrusted || event.button !== 0 || event.detail > 1 || event.metaKey ||
        event.ctrlKey || event.shiftKey || event.altKey) return;
    const selection = document.getSelection();
    if (selection && !selection.isCollapsed && selection.containsNode(live.screen, true)) return;
    // Wait for word selection. A failed picture refresh does not invalidate this press.
    const pressedAgent = target?.id;
    const focusAtPress = terminal?.focusVersion;
    picturePress = setTimeout(() => {
      if (target?.id === pressedAgent) startFromPicture(event, focusAtPress);
    }, 300);
  });
  live.screen.addEventListener('keydown', (event) => {
    if (!event.isTrusted || event.repeat || event.isComposing || event.metaKey || event.ctrlKey || event.altKey ||
        (event.key.length !== 1 && event.key !== 'Enter') || !terminal || !canType || !canPress()) return;
    if (terminalAccess.needsApp && event.key !== 'Enter' && event.key !== ' ') return;  // Not every key is a yes.
    event.preventDefault();
    event.stopPropagation();
    clearTimeout(picturePress);
    startFromPicture(event);
  });
  privateButton.addEventListener('click', (event) => {
    if ((!canOpenPrivate() && !waitingForPress()) || !canPress() || !live.enableScreen(event)) return;
    followTerminal();
    terminal?.start(event);
  });
  stage.append(live.section, hint, locked);
  if (terminal) stage.append(terminal.section);
  section.append(warning, refusal, live.controls, stage, terminalStatus);
  section.append(notes);
  notes.addEventListener('toggle', syncNotes);
  paint();

  return {
    section,
    screen: live.screen,
    resume: live.resume,
    hide: live.hide,
    privateButton,
    chooseScreen: live.choose,
    follow(next, nextReceiver, isVisible) {
      if ((next?.id ?? null) !== (target?.id ?? null)) {
        clearTimeout(picturePress);
        notes.open = false;
      }
      if (!isVisible) clearTimeout(picturePress);
      target = next;
      receiver = nextReceiver;
      visible = isVisible;
      followTerminal();
      followScreen();
      paint();
    },
    focusChanged: () => terminal?.focusChanged(),
    dispose() {
      target = receiver = null;
      visible = false;
      clearTimeout(picturePress);
      live.dispose();
      terminal?.dispose();
    },
  };
}
