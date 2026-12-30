export function createMapStatus(host) {
  const doc = host.ownerDocument;
  const announcement = doc.createElement('div');
  announcement.className = 'wm-map-empty-center';
  announcement.setAttribute('aria-live', 'polite');

  const surface = doc.createElement('div');
  surface.className = 'wm-map-status';

  const notice = doc.createElement('section');
  notice.className = 'wm-map-scene-notice';
  notice.setAttribute('aria-labelledby', 'wm-map-scene-notice-title');
  const noticeHeading = doc.createElement('h2');
  noticeHeading.id = 'wm-map-scene-notice-title';
  noticeHeading.textContent = '3D map unavailable';
  const guidance = doc.createElement('p');
  guidance.textContent = 'Directory and Activity still work. Try opening the Map in a browser with WebGL 2.';
  notice.append(noticeHeading, guidance);

  const card = doc.createElement('section');
  card.className = 'wm-map-empty';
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
  surface.append(notice, card);
  announcement.append(surface);

  let empty = false;
  let live = false;
  let unavailable = false;

  function update() {
    card.hidden = !(empty && live);
    notice.hidden = !unavailable;
    surface.hidden = card.hidden && notice.hidden;
    surface.tabIndex = !card.hidden && !notice.hidden ? 0 : -1;
  }

  update();
  host.prepend(announcement);

  return {
    setSceneUnavailable(value) {
      unavailable = value;
      update();
    },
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
