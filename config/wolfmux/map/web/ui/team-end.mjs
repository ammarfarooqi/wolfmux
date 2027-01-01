// "End team": stops all its agents and keeps all work. The page only asks. The app shows who stops and whether
// somebody may be typing there, and the finger there ends the team.
import { openSheet } from './sheet.js';

const WORDS = {
  done: (name) => `${name} is ended. All work is still on disk. The team stays in the list as stopped.`,
  running: (name) => `${name} is still being ended. The Map shows when its agents have stopped.`,
  unknown: () => 'What came of it is not known. Look at the team’s agents before you try again.',
};
const TROUBLE = {
  partly: 'some agent of this team may still run. The Wolfmux window says which.',
  failed: 'the team was not ended. The Wolfmux window says why.',
  refused: 'Wolfmux refused it and changed nothing. The Wolfmux window says why.',
  busy: 'another Touch ID window is open. Finish that one first.',
  off: 'this works only in the Mac app with Touch ID set up.',
};

// How many stop, from what the Map knows. Not known is said, never guessed.
export function whoStops({ known, running }) {
  if (!known) return 'This stops all agents of the team. How many run is not known here; the next window says it.';
  return `This stops ${running} ${running === 1 ? 'agent' : 'agents'}.`;
}

export function openEndTeam({ act, project, projectName, team, totals, document: doc = globalThis.document }) {
  const make = (tag, className, text) => {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const body = make('div', 'wm-team-form');
  const note = make('div', 'wm-team-note');
  note.append(make('strong', '', 'All work stays on disk'),
    make('p', '', 'Folders, branches, changes not yet saved in git and chat histories stay. Only build output that can be made again may go.'));
  const status = make('p', 'wm-team-status');
  status.setAttribute('role', 'status');
  body.append(make('p', '', whoStops(totals)), note, status);
  const sheet = openSheet({ title: `End ${team}?`, subtitle: projectName, body, document: doc });
  let asking = false;

  async function send() {
    if (asking) return;
    asking = true;
    sheet.setError('');
    sheet.setBusy(true);
    status.textContent = 'Look at the Wolfmux window: it names every agent that stops and asks for your finger.';
    let word;
    try {
      word = await act({ act: 'team-end', project, team, wish: {} });
    } catch {
      word = 'unknown';
    }
    asking = false;
    sheet.setBusy(false);
    status.textContent = WORDS[word]?.(team) ?? '';
    sheet.setError(word === 'cancelled' || WORDS[word] ? '' : TROUBLE[word] ?? TROUBLE.refused);
    if (WORDS[word]) sheet.setActions([{ label: 'Done', primary: true, onClick: () => sheet.close() }]);
  }
  sheet.setActions([{ label: 'Cancel', onClick: () => sheet.close() }, { label: 'End team', primary: true, onClick: send }]);
}
