// Run with node --test config/wolfmux/map/web/ui/model.test.mjs. Uses generated data only.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

import {
  ageText, attentionTargets, createSnapshotFreshness, describeEvent, groupDirectory, hasTeamData, mergeEvents,
  messageConnectionText,
  snapshotAge, sortTasks, stateLabel, timeSince,
} from './model.mjs';
import { alertCount, drawerAlerts, workCount } from './commands.mjs';
import { agentPullRequests, githubAgeText, pullRequestFacts } from './github.mjs';

const githubFixture = JSON.parse(readFileSync(new URL('../../../../../tests/map/github-snapshot.json', import.meta.url)));

const NOW = '2026-12-29T09:30:00.000Z';
const BEFORE = '2026-12-29T09:27:30.000Z';
const now = Date.parse(NOW);

test('shows unknown, recent, and elapsed times without negative ages', () => {
  assert.equal(ageText(null), 'not known');
  assert.equal(ageText(timeSince('invalid', now)), 'not known');
  assert.equal(ageText(timeSince(NOW, now - 1000)), 'just now');
  assert.equal(ageText(59), '59 s ago');
  assert.equal(ageText(timeSince(BEFORE, now)), '2 min ago');
  assert.equal(ageText(3600), '1 hr ago');
  assert.equal(ageText(86400), '1 d ago');
});

test('data age uses server age when the browser clock is behind', () => {
  assert.equal(snapshotAge({ at: BEFORE, stale_seconds: 10 }, now, now + 5000), 155);
  assert.equal(snapshotAge({ at: NOW, stale_seconds: 20 }, now - 7000, now), 27);
  assert.equal(snapshotAge({ at: null, stale_seconds: null }, now, now), null);
});

test('messages can be live while the age of the agent data keeps increasing', () => {
  let elapsed = 0;
  const status = createSnapshotFreshness(() => elapsed, 0, () => elapsed);
  status.observe({ at: NOW, served_at: new Date(now + 11_000).toISOString(), stale_seconds: 11 });
  const options = { label: 'Agents ', staleAfter: 12 };
  assert.equal(status.isCurrent(), true);
  assert.equal(messageConnectionText('live') + ' · ' + status.text(options), 'Messages live · Agents 11 s ago');
  elapsed = 1000;
  assert.equal(status.isCurrent(), false);
  assert.equal(messageConnectionText('live') + ' · ' + status.text(options), 'Messages live · Old data · Agents 12 s ago');
  assert.equal(messageConnectionText('lost'), 'Messages disconnected');
});

test('startup hides the saved snapshot age until a fresh snapshot arrives', () => {
  let elapsed = 800;
  const status = createSnapshotFreshness(() => elapsed);
  status.observe({ at: BEFORE, served_at: '2026-12-29T09:30:00.800Z' });
  assert.equal(status.text(), 'Loading the current state');
  elapsed = 2100;
  status.observe({ at: '2026-12-29T09:30:01Z', served_at: '2026-12-29T09:30:02.100Z' });
  assert.equal(status.text(), 'Updated just now');
});

test('startup reports old data and its server-based age after twenty seconds', () => {
  let elapsed = 500;
  const status = createSnapshotFreshness(() => elapsed);
  status.observe({ at: '2026-12-29T09:27:00Z', served_at: '2026-12-29T09:30:00.500Z' });
  assert.equal(status.timeUntilWarning(), 19_500);
  elapsed = 19_999;
  assert.equal(status.text(), 'Loading the current state');
  elapsed = 20_000;
  assert.equal(status.text(), 'Old data · Updated 3 min ago');
});

test('a first snapshot built during page opening shows its age immediately', () => {
  let elapsed = 1400;
  const status = createSnapshotFreshness(() => elapsed);
  status.observe({ at: '2026-12-29T09:30:01Z', served_at: '2026-12-29T09:30:01.400Z' });
  assert.equal(status.text(), 'Updated just now');
  elapsed = 7400;
  assert.equal(status.text(), 'Updated 6 s ago');
});

test('a cached observation up to a minute old is current on opening', () => {
  let elapsed = 500;
  const take = () => createSnapshotFreshness(() => elapsed, 0, () => elapsed);
  const under = take();
  under.observe({ at: '2026-12-29T09:29:36Z', served_at: '2026-12-29T09:30:00.500Z' });
  assert.equal(under.text(), 'Updated 24 s ago');
  const exact = take();
  exact.observe({ at: '2026-12-29T09:29:00Z', served_at: '2026-12-29T09:30:00.500Z' });
  assert.equal(exact.text(), 'Old data · Updated 1 min ago');
  elapsed += 35_499;
  assert.equal(under.text(), 'Updated 59 s ago');
  elapsed += 1;
  assert.equal(under.text(), 'Old data · Updated 1 min ago');
});

test('the displayed age keeps growing when the navigation clock pauses during sleep', () => {
  let elapsed = 500;
  let wall = 120_000;
  const status = createSnapshotFreshness(() => elapsed, 0, () => wall);
  status.observe({ at: NOW, served_at: '2026-12-29T09:30:00.500Z' });
  assert.equal(status.text(), 'Updated just now');

  elapsed += 1000;
  wall += 3 * 60 * 60 * 1000;
  assert.equal(status.text(), 'Old data · Updated 3 hr ago');

  elapsed += 6000;
  wall = 110_000;
  assert.equal(status.text(), 'Updated 7 s ago');
});

test('a freshly stamped startup placeholder is not a current observation', () => {
  let elapsed = 500;
  const status = createSnapshotFreshness(() => elapsed);
  status.observe({ at: NOW, served_at: '2026-12-29T09:30:00.500Z',
    problems: [{ project: null, what: 'Live state is still being read.' }] });
  assert.equal(status.text(), 'Loading the current state');
  elapsed = 20_000;
  assert.equal(status.text(), 'Current state is unavailable');
});

test('distinguishes an empty dashboard from an unavailable sample', () => {
  const problems = [{ project: null, what: 'Dashboard sampling' }];
  assert.equal(hasTeamData(undefined), false);
  assert.equal(hasTeamData({ projects: [{ teams: [] }], problems }), false);
  assert.equal(hasTeamData({ projects: [], problems: [] }), true);
  assert.equal(hasTeamData({ projects: [{ teams: [{}] }], problems }), true);
});

test('puts the active hub first, separates stopped agents, and searches both groups', () => {
  const team = (name, agents, is_hub = false) => ({
    name, id: 'p/' + name, agents, is_hub, state: agents.some(({ state }) => state === 'running') ? 'running' : 'stopped',
  });
  const agent = (role, kind, state, model) => ({ role, kind, state, model });
  const projects = [{ id: 'demo', teams: [
    team('aardvark', [agent('builder', 'worker', 'stopped')]),
    team('alpha', [agent('worker10', 'worker', 'running'), agent('worker2', 'worker', 'running', 'Sonnet'),
      agent('boss', 'lead', 'running'), agent('reviewer', 'worker', 'stopped')]),
    team('Zulu', [agent('lead', 'lead', 'running')], true),
  ] }];
  const grouped = groupDirectory(projects);
  assert.deepEqual(grouped.map(({ team, active }) => [team.name, active]), [
    ['Zulu', true], ['alpha', true], ['aardvark', false],
  ]);
  assert.deepEqual(grouped[1].running.map(({ role }) => role), ['boss', 'worker2', 'worker10']);
  assert.deepEqual(grouped[1].stopped.map(({ role }) => role), ['reviewer']);
  assert.deepEqual(groupDirectory(projects, ' ALPHA sonnet ')[0].running.map(({ role }) => role), ['worker2']);
  assert.equal(groupDirectory(projects, 'builder')[0].stopped[0].role, 'builder');
  assert.equal(groupDirectory(projects, 'reviewer')[0].active, true);
  assert.equal(groupDirectory(projects, 'missing').length, 0);
});

test('keeps a team and its agents without process state in the normal directory', () => {
  const agent = { id: 'test/forge/smith', role: 'smith', kind: 'worker', state: null };
  const team = { id: 'test/forge', name: 'Forge', state: null, agents: [agent] };
  const [entry] = groupDirectory([{ id: 'test', teams: [team] }], 'smith');
  assert.equal(entry.stoppedTeam, false);
  assert.deepEqual(entry.notKnown, [agent]);
  assert.deepEqual(entry.running, []);
  assert.deepEqual(entry.stopped, []);
});

test('merges event batches newest first, deduplicates, and enforces the cap', () => {
  const old = { key: 'm1', at: BEFORE };
  const event = { key: 'm2', at: NOW, subject: 'New subject' };
  const last = { key: 'm3', at: NOW };
  assert.deepEqual(mergeEvents([old, { ...event, subject: 'Old subject' }], [event, last], 2), [last, event]);
  const many = Array.from({ length: 80 }, (_, index) => ({ key: 'm' + index, at: NOW }));
  assert.equal(mergeEvents([], many).length, 40);
});

test('sorts urgent task states', () => {
  const tasks = [{ status: 'open' }, { status: 'review' }, { status: 'blocked' }, { status: 'in_progress' }];
  assert.deepEqual(sortTasks(tasks).map(({ status }) => status), ['blocked', 'review', 'in_progress', 'open']);
  assert.equal(tasks[0].status, 'open');
});

test('cycles available alerts in priority order with a single stop for the lighthouse', () => {
  const trouble = [
    { kind: 'human_mail', count: 2, team: 'harbour' },
    { kind: 'human_mail', count: 1, team: 'quay' },
    { kind: 'blocked', agent: 'b', since: NOW },
    { kind: 'blocked', agent: 'c', since: BEFORE },
    { kind: 'blocked', agent: null },
    { kind: 'lead_down', team: 'd' },
    { kind: 'approval', agent: 'a' },
  ];
  const queue = attentionTargets(trouble);
  assert.deepEqual(queue.map(({ target }) => target), [
    { agent: 'a' }, { agent: 'c' }, { agent: 'b' }, { team: 'd' }, { human: true },
  ]);
  assert.equal(queue.at(-1).item.count, 3);
});

test('activity uses the real reporting actor when available', () => {
  const label = (id) => id || 'not known';
  assert.equal(describeEvent({ kind: 'task_status', status: 'review', by: 'reader', from: 'lead', subject: 'Paper' }, label),
    'reader reported: Paper');
  assert.equal(describeEvent({ kind: 'task_assigned', from: 'lead', subject: 'Paper' }, label), 'lead assigned: Paper');
  assert.equal(describeEvent({ kind: 'message', from: null, subject: null }, label), 'not known sent a message: not known');
});

test('GitHub PRs count once per row below approvals and stay out of the attention cycle', () => {
  const { on, off } = githubFixture;
  const approval = { kind: 'approval', agent: on.trouble[0].agent };
  const snapshot = { ...on, trouble: [...on.trouble, approval] };
  assert.equal(workCount(snapshot), 1);
  assert.equal(alertCount(snapshot), 4);
  assert.deepEqual(drawerAlerts(snapshot), [approval, ...on.trouble]);
  assert.deepEqual(attentionTargets(snapshot.trouble).map(({ item }) => item), [approval]);
  assert.equal(alertCount({ ...snapshot, github: off.github }), 1);
});

test('GitHub Activity identifies each PR and distinguishes seen time from GitHub time', () => {
  const lines = githubFixture.on.recent_events.map((event) => describeEvent(event, () => 'alpha'));
  assert.match(lines[0], /opened.*example-org\/shop #106/i);
  assert.doesNotMatch(lines[0], /\bseen\b/);
  for (const [index, label] of ['Review asked', 'Checks passed', 'Checks failed', 'Merge conflict', 'Changes requested'].entries()) {
    assert.ok(lines[index + 1].startsWith(label));
    assert.match(lines[index + 1], /\bseen\b/);
  }
  assert.match(lines.at(-1), /merged.*#109/i);
  assert.doesNotMatch(lines.at(-1), /\bseen\b/);
});

test('GitHub facts cover drafts, merged requests, check states, and the stale threshold', () => {
  const { on, off, no_gh, no_login } = githubFixture;
  const facts = new Map(on.prs.map((pr) => [pr.number, pullRequestFacts(pr)]));
  assert.deepEqual(facts.get(101), ['Open', 'Checks failed (2 failed, 1 running, 5 passed)', 'Merge conflict']);
  assert.deepEqual(facts.get(102), ['Draft', 'Checks passed (6 passed)', 'Changes requested']);
  assert.ok(facts.get(103).includes('Review asked (2)'));
  assert.match(facts.get(104)[1], /^Checks waiting/);
  assert.match(facts.get(105)[1], /^Checks cancelled/);
  assert.ok(facts.get(106).includes('Approved'));
  assert.deepEqual(facts.get(107), ['Open', 'No checks', 'Merge conflict not known yet']);
  assert.deepEqual(facts.get(109), ['Merged']);
  assert.deepEqual(agentPullRequests(on, 'shop-1a2b3c/web/alpha').map(({ number }) => number), [101, 103, 105, 106, 107, 109]);
  for (const snapshot of [off, no_gh, no_login]) assert.deepEqual(agentPullRequests(snapshot, 'shop-1a2b3c/web/alpha'), []);
  assert.equal(githubAgeText(on.prs[0].checked_at, Date.parse('2026-01-15T10:03:00Z')), '');
  assert.equal(githubAgeText(on.prs[0].checked_at, Date.parse('2026-01-15T10:03:01Z')), 'Last checked 3 min ago');
  assert.equal(githubAgeText(on.prs.at(-1).checked_at, Date.parse('2026-01-15T10:00:00Z')), 'Last checked 8 min ago');
});

test('non-string state values display as unknown', () => {
  for (const invalid of [null, false, 42, ['open'], { status: 'open' }]) {
    assert.equal(stateLabel(invalid), 'not known');
  }
  assert.equal(stateLabel('in_progress'), 'In progress');
});
