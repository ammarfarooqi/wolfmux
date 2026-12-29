import { createLayout } from './layout.js';

export function createScene(canvasHost, { onSelect }) {
  const layout = createLayout();
  const label = document.createElement('p');
  label.textContent = 'Loading the team map…';
  canvasHost.append(label);

  return {
    setSnapshot(snapshot) {
      const map = layout(snapshot);
      label.textContent = `${map.teams.size} teams · ${map.seats.size - 1} agents`;
    },
    playEvents() {},
    select() {},
    focusTeam() {},
    dispose() {
      label.remove();
      onSelect = null;
    },
  };
}
