import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Group, Vector3 } from '../vendor/three.module.min.js';
import { createIslandLayout } from './island-layout.js';
import * as islands from '../themes/islands.js';
import { stepTool } from '../themes/coast/jobs.js';
import { castMember } from '../themes/coast/cast.js';
import { perform } from '../themes/coast/performance.js';
import { stationOffset } from '../themes/coast/poses.js';
import { activity, attention, createSampleClock, currentTask, figurePose, job, lastWrite, stepKind, taskTitle, work } from './activity.js';

const at = '2026-12-29T12:00:00.000Z';
const fresh = '2026-12-29T11:59:00.000Z';
const old = '2026-12-29T11:58:59.999Z';
const review = { status: 'review', class: 'review' };
const permission = { since: fresh };
const code = { status: 'in_progress', class: 'code' };
const blocked = { status: 'blocked', class: 'security' };
const agent = { state: 'running', kind: 'worker', role: 'code-review', tasks: [], wrote_at: fresh };

test('activity describes observed writes independently of task attention', () => {
  assert.equal(activity({ ...agent, state: null, tasks: [blocked], approval: permission }, at), 'unknown');
  assert.equal(activity({ ...agent, state: 'stopped', tasks: [blocked], approval: permission }, at), 'stopped');
  assert.equal(activity({ ...agent, tasks: [blocked], approval: permission }, at), 'working');
  assert.equal(activity({ ...agent, tasks: [review], wrote_at: old }, at), 'quiet');
  assert.equal(activity({ ...agent, wrote_at: '2026-12-29T11:50:00Z' }, at), 'quiet');
  assert.equal(activity({ ...agent, wrote_at: '2026-12-29T11:49:59.999Z' }, at), 'asleep');
  assert.equal(activity({ ...agent, wrote_at: null }, at), 'unknown');
  assert.equal(activity({ ...agent, wrote_at: '2026-12-29T12:00:00.001Z' }, at), 'unknown');
  assert.equal(attention({ ...agent, tasks: [blocked], approval: permission }), 'blocked');
  assert.equal(attention({ ...agent, tasks: [review], approval: permission }), 'approval');
  assert.equal(attention({ ...agent, tasks: [review] }), 'review');
});

test('a blocked task keeps its marker while a lead writes on another task', () => {
  const lead = { ...agent, kind: 'lead', tasks: [code, blocked] };
  const status = attention(lead);
  assert.equal(status, 'blocked');
  assert.equal(figurePose({ activity: activity(lead, at), attention: status }), 'working');
  assert.equal(figurePose({ activity: activity(lead, Date.parse(at) + 1), attention: status }), 'waiting');
});

test('classic islands separate station markers from active and waiting poses', () => {
  const actors = [
    { ...agent, id: 'busy', kind: 'lead', tasks: [code, blocked] },
    { ...agent, id: 'quiet', wrote_at: null, tasks: [blocked] },
    { ...agent, id: 'question', doing: { kind: 'waiting' } },
    { ...agent, id: 'permission', approval: permission, tasks: [blocked] },
  ];
  const team = { id: 'harbor', name: 'Harbor', is_hub: true, agents: actors };
  const map = createIslandLayout(islands)({ at, projects: [{ teams: [team] }] });
  assert.equal(map.seats.get('busy').activity, 'blocked');
  assert.equal(map.seats.get('busy').pose, 'working');
  assert.equal(map.seats.get('quiet').pose, 'blocked');
  assert.equal(map.seats.get('question').pose, 'approval');
  assert.equal(map.seats.get('permission').pose, 'blocked');
  assert.equal(map.teams.get('harbor').working, 1);
});

test('only observed work animates the workstation and confirmed waits put tools down', () => {
  for (const [sample, expected] of [
    [{}, 'working'],
    [{ doing: { kind: 'waiting' } }, 'waiting'],
    [{ approval: { since: fresh } }, 'waiting'],
    [{ kind: 'lead', tasks: [code, blocked] }, 'working'],
    [{ tasks: [blocked] }, 'working'],
    [{ tasks: [blocked], wrote_at: '2026-12-29T11:58:00.000Z' }, 'waiting'],
    [{ tasks: [blocked], approval: permission }, 'waiting'],
    [{ tasks: [blocked], doing: { kind: 'waiting' } }, 'waiting'],
    [{ wrote_at: old }, 'quiet'],
    [{ wrote_at: '2026-12-29T11:45:00Z' }, 'asleep'],
    [{ wrote_at: null }, 'unknown'],
    [{ wrote_at: null, approval: { since: fresh } }, 'waiting'],
    [{ state: 'stopped', tasks: [blocked] }, 'stopped'],
  ]) {
    const current = { ...agent, doing: { kind: 'editing' }, ...sample };
    const state = {
      activity: activity(current, at), attention: attention(current), stepKind: stepKind(current), approval: !!current.approval,
    };
    state.activity = figurePose(state);
    assert.equal(state.activity, expected);
    assert.equal(stepTool(state), expected === 'working' ? 'pencil' : null);

    const root = new Group();
    const work = new Group();
    const joints = Object.fromEntries(
      ['body', 'head', 'arm1', 'arm-1', 'wrist1', 'wrist-1'].map(name => [name, new Group()]),
    );
    const pose = perform({ root, joints, job: 'builder', seed: 0, state, work });
    pose.update(0, false);
    assert.equal(work.rotation.z !== 0 || work.scale.y !== 1, expected === 'working');
    pose.update(2, false);
    assert.equal(work.rotation.z !== 0 || work.scale.y !== 1, expected === 'working');

    pose.update(0, true);
    assert.equal(work.rotation.z, 0);
    assert.equal(work.scale.y, 1);
    const staticPose = [
      root.scale.y, joints.body.rotation.x, joints.head.rotation.x, joints.head.rotation.y,
      joints.arm1.rotation.x, joints['arm-1'].rotation.x,
    ];
    if(expected==='working')assert.ok(joints.body.rotation.x>0,'work leans into the desk');
    if(expected==='quiet'||expected==='unknown')assert.ok(joints.arm1.rotation.x>0,'idle parks the arm');
    if(expected==='waiting')assert.ok(joints.head.rotation.x<0,'waiting looks up');
    if(expected==='asleep')assert.ok(root.scale.y<1,'sleep slumps');
    if(expected==='stopped')assert.deepEqual(staticPose,[1,0,0,0,0,0]);
    pose.update(2, true);
    assert.deepEqual([
      root.scale.y, joints.body.rotation.x, joints.head.rotation.x, joints.head.rotation.y,
      joints.arm1.rotation.x, joints['arm-1'].rotation.x,
    ], staticPose);
  }
});

test('each cast has a desk-facing work pose, low idle and person-facing request', () => {
  for (const job of ['lead', 'builder', 'designer', 'reviewer', 'checker', 'security',
    'reader', 'writer', 'comms', 'operator', 'crew']) {
    for (const activity of ['working', 'quiet', 'waiting']) {
      const { root, joints, seed } = castMember(new Group(), job, job + '/pose-test');
      const state = { job, activity };
      const animation = perform({
        root, joints, job, seed, state, work: new Group(), seat: 1, stationHeading: 1,
      });
      const torso = joints.body.rotation.x;
      const gaze = joints.head.rotation.x;
      animation.update(0, true);
      assert.equal(Boolean(stepTool(state)), activity === 'working', job + ' ' + activity);
      assert.equal(root.rotation.y < 0, activity === 'waiting', job + ' ' + activity);
      assert.equal(joints.body.rotation.x > torso, activity === 'working', job + ' ' + activity);
      assert.equal(joints.head.rotation.x < gaze, activity === 'waiting', job + ' ' + activity);
      for (const seconds of [0, 0.7, 2.1, 4.3]) animation.update(seconds, false);
    }
  }
});

test('waiting reaches above the face and standing workers leave space around the desk', () => {
  for (const [job, hand, tip] of [
    ['builder', 'wrist-1', new Vector3(0, -.76, 0)],
    ['designer', 'arm-1,1', new Vector3(-.719, .75, .35)],
  ]) {
    const cast = castMember(new Group(), job, job + '/raised-hand');
    const state = { job, activity: 'waiting' };
    perform({ ...cast, state, work: new Group(), stationHeading: -.577 }).update(0, true);
    const up = cast.joints[hand].localToWorld(tip).y;
    const head = cast.joints.head.getWorldPosition(new Vector3()).y;
    assert.ok(up > head + .35, job + ' raises its right hand above its face');
    assert.ok(stationOffset(state) < stationOffset({ job, activity: 'quiet' }));
    assert.ok(stationOffset({ job, activity: 'quiet' }) < -.8);
  }
  assert.ok(stationOffset({ job: 'checker', activity: 'quiet' }) > 1,
    'the quiet drone rests on the worktop');
});

test('the sleeping drone lands while the painter hangs empty tentacles', () => {
  const drone = castMember(new Group(), 'checker', 'landing');
  const makeSleep = cast => perform({
    ...cast, state: { activity: 'asleep' }, work: new Group(),
  });
  const sleepDrone = makeSleep(drone);
  sleepDrone.update(0, true);
  const height = drone.joints.body.position.y;
  assert.ok(height < .75);
  assert.ok(drone.joints.body.rotation.z > .15);
  const rotor = drone.joints.rotor1.rotation.y;
  sleepDrone.update(4, false);
  assert.equal(drone.joints.body.position.y, height);
  assert.equal(drone.joints.rotor1.rotation.y, rotor);

  const painter = castMember(new Group(), 'designer', 'sleeping-painter');
  makeSleep(painter).update(0, true);
  assert.ok(painter.joints['arm1,0'].rotation.z < -1.4);
  assert.ok(painter.joints['arm-1,1'].rotation.z > 1.6);
  assert.ok(painter.joints['brush1,0'].scale.y < .01);
});

test('cached snapshots never delay a transition between observations', () => {
  const clock = createSampleClock();
  clock.update(at, 300);
  assert.equal(activity(agent, clock.now(300)), 'working');
  clock.update(at, 2500);
  assert.equal(activity(agent, clock.now(2500)), 'quiet');
  clock.update('2026-12-29T12:00:01Z', 2600);
  assert.equal(clock.now(2600), Date.parse(at) + 2300);
  assert.equal(activity(agent, clock.now(600_500)), 'asleep');
});

test('work uses title, role, then class, with leads always planning', () => {
  const open = { status: 'open', class: 'design' };
  assert.equal(currentTask({ tasks: [open, review, blocked, code] }), code);
  assert.equal(work({ ...agent, role: 'worker', tasks: [open, review, blocked, code] }), 'code');
  assert.equal(work({ ...agent, role: 'worker', tasks: [open, review, blocked] }), 'security');
  assert.equal(work({ ...agent, kind: 'lead', tasks: [{ ...open, title: 'Build it' }] }), 'lead');
  assert.equal(work({ ...agent, role: 'docs-scout', tasks: [{ status: 'open', class: null }] }), 'writing');
  assert.equal(work({ ...agent, role: 'docs-scout', tasks: [{ ...blocked, title: 'Build a screen' }] }), 'code');
  assert.equal(work({ ...agent, role: 'release', tasks: [{ ...blocked, title: 'Fixer is here' }] }), 'mechanical');
  assert.equal(work({ ...agent, role: 'backend', tasks: [{ ...blocked, title: 'Map the dependency' }] }), 'reading');
  assert.equal(work({ ...agent, role: 'readme', tasks: [] }), 'general');
  assert.equal(work({ ...agent, role: 'worker', tasks: [{ status: 'open', class: 'unknown' }] }), 'general');
});

test('still and near-zoom signs describe available timestamps and fit the title', () => {
  assert.equal(lastWrite({ ...agent, wrote_at: old }, at), 'wrote 1 min ago');
  assert.equal(lastWrite({ ...agent, wrote_at: null }, at), 'last write not known');
  const title = '🗺'.repeat(60);
  const short = taskTitle({ ...agent, tasks: [{ status: 'open', title }] });
  assert.equal(Array.from(short).length, 48);
  assert.ok(short.endsWith('…'));
});

test('jobs recognize the contracted role words and numeric suffixes', () => {
  const table = {
    security: 'sec security dbsec mapsec redteam',
    checker: 'check checks checker accesscheck filescheck rulescheck audit',
    reviewer: 'rev review reviewer rev2183 pr2238',
    designer: 'design designer redesign msgdesign look icons motion hero',
    comms: 'comms communication letters',
    writer: 'docs writer legaldraft seo',
    reader: 'reader scout explore mapper search',
    operator: 'operator ops install setup release launch launcher backups config integration',
    builder: 'build builder dev fixer server backend web ui msgui searchui autoui feed panel scene api storage',
  };
  for (const [expected, roles] of Object.entries(table)) {
    for (const role of roles.split(' ')) assert.equal(job({ kind: 'worker', role }), expected, role);
  }
  assert.equal(job({ kind: 'lead', role: 'mapsec' }), 'lead');
  assert.equal(job({ role: 'operator-review' }), 'reviewer');
  assert.equal(job({ role: 'setup-rev' }), 'reviewer');
  assert.equal(job({ role: 'web-security2' }), 'security');
  assert.equal(job({ role: 'ui-design' }), 'designer');
  assert.equal(job({ role: 'pr' }), 'crew');
});

test('jobs use current task class only when the role is otherwise unknown', () => {
  const classes = {
    code: 'builder', review: 'reviewer', security: 'security', design: 'designer',
    reading: 'reader', writing: 'writer', mechanical: 'operator',
  };
  for (const [taskClass, expected] of Object.entries(classes)) {
    const tasks = [{ status: 'open', class: 'security' }, { status: 'in_progress', class: taskClass }];
    assert.equal(job({ role: 'nida', tasks }), expected);
    assert.equal(job({ role: 'panel', tasks }), 'builder');
  }
  assert.equal(job({ role: 'nida' }), 'crew');
  assert.equal(job({ role: 'melma-d', tasks: [{ status: 'open', title: 'Review the release' }] }), 'crew');
});

test('step tools use the latest recognized kind for running agents only', () => {
  for (const kind of [
    'editing', 'running', 'testing', 'reading', 'searching', 'messaging',
    'thinking', 'waiting', 'finished', 'other',
  ]) assert.equal(stepKind({ ...agent, doing: { kind, text: 'Ignored by the figure' } }), kind);
  assert.equal(stepKind({ ...agent, doing: { kind: 'future-tool' } }), 'other');
  assert.equal(stepKind({ ...agent, doing: { kind: 42 } }), null);
  assert.equal(stepKind({ ...agent, doing: { kind: '' } }), null);
  assert.equal(stepKind({ ...agent, doing: null }), null);
  assert.equal(stepKind(agent), null);
  assert.equal(stepKind({ ...agent, state: 'stopped', doing: { kind: 'editing' } }), null);
  assert.equal(stepKind({ ...agent, state: null, doing: { kind: 'editing' } }), null);
});
