export function createEmptyState(host) {
  const doc = host.ownerDocument;
  const announcement = doc.createElement('div');
  announcement.className = 'wm-map-empty-center';
  announcement.setAttribute('aria-live', 'polite');

  const card = doc.createElement('section');
  card.className = 'wm-map-empty';
  card.hidden = true;
  card.setAttribute('aria-labelledby', 'wm-map-empty-title');

  const heading = doc.createElement('h2');
  heading.id = 'wm-map-empty-title';
  heading.textContent = 'Start your first team';
  const description = doc.createElement('p');
  description.textContent = 'The Map shows what your teams are working on and where they need you.';

  const terminal = doc.createElement('p');
  terminal.className = 'wm-map-empty-terminal';
  terminal.textContent = 'Run in Terminal';
  const command = doc.createElement('code');
  const start = doc.createElement('span');
  start.textContent = 'teamctl start';
  command.append('cd ~/code/your-project && ', start);

  const prerequisites = doc.createElement('p');
  prerequisites.className = 'wm-map-empty-prerequisites';
  prerequisites.textContent = 'Replace ~/code/your-project with a Git repository that has at least one commit. Sign in to Claude Code before starting.';
  card.append(heading, description, terminal, command, prerequisites);
  announcement.append(card);
  host.prepend(announcement);

  let empty = false;
  let live = false;

  function update() {
    card.hidden = !(empty && live);
  }

  return {
    setSnapshot(snapshot) {
      // The feed can return an empty list before reading live state or when the read fails.
      empty = !snapshot.problems?.length && snapshot.projects.every(({ teams }) => teams.length === 0);
      update();
    },
    setConnection(events, snapshot) {
      live = snapshot === 'live' && events !== 'lost';
      update();
    },
  };
}
