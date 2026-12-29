import assert from 'node:assert/strict';
import { test } from 'node:test';
import { activity, currentTask, job, lastWrite, taskTitle, work } from './activity.js';

const at = '2026-12-29T12:00:00.000Z';
const fresh = '2026-12-29T11:59:00.000Z';
const old = '2026-12-29T11:58:59.999Z';
const review = { status: 'review', class: 'review' };
const blocked = { status: 'blocked', class: 'security' };
const agent = { state: 'running', kind: 'worker', role: 'code-review', tasks: [], wrote_at: fresh };

test('activity follows precedence and uses the snapshot sample time', () => {
  const permission = { since: fresh };
  assert.equal(activity({ ...agent, state: null, tasks: [blocked], approval: permission }, at), 'unknown');
  assert.equal(activity({ ...agent, state: 'stopped', tasks: [blocked], approval: permission }, at), 'stopped');
  assert.equal(activity({ ...agent, tasks: [blocked], approval: permission }, at), 'blocked');
  assert.equal(activity({ ...agent, tasks: [review], approval: permission }, at), 'approval');
  assert.equal(activity({ ...agent, tasks: [review] }, at), 'working');
  assert.equal(activity({ ...agent, tasks: [review], wrote_at: old }, at), 'review');
  assert.equal(activity({ ...agent, wrote_at: old }, at), 'still');
  assert.equal(activity({ ...agent, wrote_at: null }, at), 'still');
  assert.equal(activity({ ...agent, wrote_at: '2026-12-29T12:00:00.001Z' }, at), 'still');
});

test('work uses title, role, then class, with leads always planning', () => {
  const open = { status: 'open', class: 'design' };
  const code = { status: 'in_progress', class: 'code' };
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
    operator: 'install setup release launch launcher backups config integration',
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
