import assert from 'node:assert/strict';
import { test } from 'node:test';
import { describeRepeat, formatScheduleTime, nextRunLabel, resultLabel } from './schedules.mjs';

test('describes chosen days at their saved wall time', () => {
  assert.equal(describeRepeat({ days: [0, 1, 2, 3, 4], time: '09:00' }), 'Weekdays at 09:00');
  assert.equal(describeRepeat({ days: [0, 4], time: '21:45' }), 'Mon, Fri at 21:45');
  assert.equal(describeRepeat({ days: [0, 1, 2, 3, 4, 5, 6], time: '07:00' }), 'Every day at 07:00');
});

test('formats each date in its saved zone', () => {
  const monday = Date.parse('2027-01-04T04:00:00Z') / 1000;
  assert.match(formatScheduleTime(monday, 'Asia/Karachi', 'en-US'), /Mon, Jan 4.*9:00 AM.*GMT\+5/);
  assert.match(formatScheduleTime(monday, 'America/New_York', 'en-US'), /Sun, Jan 3.*11:00 PM.*EST/);
  assert.equal(formatScheduleTime(monday, 'Invalid/Zone', 'en-US'), 'Time unavailable');
});

test('reports the outstanding due time, paused state and unknown outcome', () => {
  const now = Date.parse('2027-01-04T04:00:00Z') / 1000;
  assert.match(nextRunLabel({ paused: false, next_at: now, zone: 'Asia/Karachi' }, now), /^Due · /);
  assert.equal(nextRunLabel({ paused: true, next_at: null }, now), 'Paused');
  assert.equal(nextRunLabel({ paused: true, expired: true, next_at: null }, now), 'Expired');
  assert.equal(nextRunLabel({ paused: false, next_at: null }, now), 'Not known');
  assert.equal(resultLabel('unknown'), 'Started, outcome unknown');
  assert.equal(resultLabel('refused', 'receiver'), 'Paused, receiver changed');
  assert.equal(resultLabel(null), 'Never run');
});
