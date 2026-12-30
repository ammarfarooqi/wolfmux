import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createWorld, loadCast } from '../themes/archipelago.js';
import { workCount } from '../ui/commands.mjs';

test('team landmarks mark the same kinds of work as What needs me', async () => {
  const blocked = { team: 'shoal/chart', kind: 'blocked' };
  const question = { team: 'shoal/dock', kind: 'human_ask' };
  const teams = [blocked.team, question.team].map((id, index) => ({
    id, name: index ? 'Dock' : 'Chart', state: 'running', is_hub: !index, agents: [],
  }));
  const snapshot = { projects: [{ id: 'shoal', teams }], trouble: [blocked, question] };
  const world = createWorld(snapshot, { quality: 'light', castFactory: await loadCast('light'), reducedMotion: true });
  const landmarks = () => teams.map(({ id }) => Boolean(world.team(id).warning));
  try {
    world.update(0);
    assert.equal(workCount(snapshot), 1);
    assert.deepEqual(landmarks(), [false, true], 'only the team waiting for an answer is urgent');

    const updated = { ...snapshot, trouble: [
      { team: blocked.team, kind: 'approval' }, { team: question.team, kind: 'lead_down' },
    ] };
    world.setSnapshot(updated);
    world.update(1);
    assert.equal(workCount(updated), 2);
    assert.deepEqual(landmarks(), [true, true]);

    const cleared = { ...snapshot, trouble: [blocked, { team: question.team, kind: 'human_mail' }] };
    world.setSnapshot(cleared);
    world.update(2);
    assert.equal(workCount(cleared), 0);
    assert.deepEqual(landmarks(), [false, false], 'blocked work and mail leave the urgent landmarks off');
  } finally {
    world.dispose();
  }
});
