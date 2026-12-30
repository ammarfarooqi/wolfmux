import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { createMapStatus } from './empty-state.mjs';

const noTeams = { projects: [], problems: [] };

function fixture() {
  function element(tag) {
    return {
      tag,
      children: [],
      attributes: {},
      append(...children) { this.children.push(...children); },
      prepend(child) { this.children.unshift(child); },
      setAttribute(name, value) { this.attributes[name] = value; },
    };
  }
  const host = element('div');
  host.ownerDocument = { createElement: element };
  const state = createMapStatus(host);
  const [announcement] = host.children;
  const [surface] = announcement.children;
  const [notice, card] = surface.children;
  return { state, announcement, surface, notice, card };
}

test('a healthy zero-team snapshot shows a named card with the first-team command', () => {
  const { state, announcement, card } = fixture();
  state.setSnapshot(noTeams);
  state.setConnection('live', 'live');

  assert.equal(card.hidden, false);
  assert.equal(announcement.attributes['aria-live'], 'polite');
  assert.equal(card.tag, 'section');
  const [heading, , , command] = card.children;
  assert.equal(card.attributes['aria-labelledby'], heading.id);
  assert.equal(heading.textContent, 'Start your first team');
  assert.equal(command.tag, 'code');
  const [project, start] = command.children;
  assert.equal(project + start.textContent, 'cd ~/code/your-project && teamctl start');
});

test('the card stays hidden before the first readable snapshot', () => {
  const { state, card } = fixture();
  assert.equal(card.hidden, true);
  state.setConnection('live', 'pending');
  assert.equal(card.hidden, true);
  state.setSnapshot({ ...noTeams, problems: [{ what: 'Live state is still being read.' }] });
  state.setConnection('live', 'live');
  assert.equal(card.hidden, true);
});

test('an error hides the card until the connection recovers with readable data', () => {
  const { state, card } = fixture();
  state.setConnection('live', 'lost');
  assert.equal(card.hidden, true);
  state.setSnapshot(noTeams);
  state.setConnection('live', 'live');
  assert.equal(card.hidden, false);
  state.setConnection('live', 'lost');
  assert.equal(card.hidden, true);
  state.setConnection('lost', 'live');
  assert.equal(card.hidden, true);
  state.setSnapshot({ ...noTeams, problems: [{ what: 'Could not read live state.' }] });
  state.setConnection('live', 'live');
  assert.equal(card.hidden, true);
});

test('stopped teams count even when the scene has no visible teams', () => {
  const { state, card } = fixture();
  state.setSnapshot({ projects: [{ teams: [{ state: 'stopped' }] }], problems: [] });
  state.setConnection('live', 'live');
  assert.equal(card.hidden, true);
});

test('the first team hides the card without rebuilding the panel', () => {
  const { state, surface, card } = fixture();
  state.setConnection('live', 'live');
  state.setSnapshot({ projects: [{ teams: [] }], problems: [] });
  assert.equal(card.hidden, false);
  state.setSnapshot({ projects: [{ teams: [] }, { teams: [{ state: 'running' }] }], problems: [] });
  assert.equal(card.hidden, true);
  assert.equal(surface.children[1], card);
});

test('the scene notice can appear independently of first-team instructions', () => {
  const { state, surface, notice, card } = fixture();
  assert.equal(surface.hidden, true);
  state.setSceneUnavailable(true);
  assert.equal(surface.hidden, false);
  assert.equal(notice.hidden, false);
  assert.equal(card.hidden, true);

  state.setSnapshot(noTeams);
  state.setConnection('live', 'live');
  assert.equal(notice.hidden, false);
  assert.equal(card.hidden, false);

  state.setSceneUnavailable(false);
  assert.equal(notice.hidden, true);
  assert.equal(card.hidden, false);
});

test('the real Map page loads the card stylesheet', async () => {
  const page = await readFile(new URL('../index.html', import.meta.url), 'utf8');
  const links = page.match(/<link\s+[^>]*>/g) ?? [];
  assert.ok(links.some((link) => link.includes('rel="stylesheet"')
    && link.includes('href="/assets/ui/empty-state.css"')));
});
