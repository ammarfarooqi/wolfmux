import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createOverviewQuality, overviewBudget, overviewSeats } from './overview-quality.mjs';

function clock(budget) {
  let now = 0;
  return (duration, { step = 1000 / 60, eligible = true, triangles = 0, period = 1000 / 60 } = {}) => {
    for (let spent = 0; spent < duration; spent += step) {
      now += step;
      budget.observe(now, { eligible, period, triangles, calls: 0, textures: 0 });
    }
  };
}

test('sporadic redraws do not count as continuous slow frames', () => {
  for (const period of [1000 / 60, 1000 / 30]) {
    const budget = createOverviewQuality();
    const advance = clock(budget);
    advance(12_000, { step: 500, period, triangles: overviewBudget.triangles + 1 });
    assert.equal(budget.reducedEffects(), false);
    assert.equal(budget.mode(), 'all');
  }
});

test('sustained 300 ms frames reduce effects and then figure detail', () => {
  const budget = createOverviewQuality();
  const advance = clock(budget);
  advance(5000, { step: 300 });
  assert.equal(budget.reducedEffects(), true);
  assert.equal(budget.mode(), 'all');
  advance(5000, { step: 300 });
  assert.equal(budget.mode(), 'priority');
});

test('continuous slow overview draws step down, including while the camera and couriers are idle', () => {
  const budget = createOverviewQuality();
  const advance = clock(budget);
  advance(4000, { step: 1000 / 15 });
  assert.equal(budget.mode(), 'all');
  assert.equal(budget.reducedEffects(), false);
  advance(1200, { step: 1000 / 15 });
  assert.equal(budget.reducedEffects(), true);
  assert.equal(budget.mode(), 'all', 'lower effects before lowering figure detail');
  budget.setFigureCount(49);
  assert.equal(budget.reducedEffects(), true);
  advance(5000, { step: 1000 / 15 });
  assert.equal(budget.mode(), 'priority');
  advance(40_000, { step: 1000 / 15 });
  assert.equal(budget.mode(), 'priority', 'slow draws cannot qualify as calm');
  advance(28_000);
  assert.equal(budget.mode(), 'priority');
  advance(3500);
  assert.equal(budget.mode(), 'all');
});

test('repeat slowdowns need two minutes of calm and then stay in priority until reset', () => {
  const budget = createOverviewQuality();
  const advance = clock(budget);
  advance(10_000, { step: 31 });
  advance(31_000);
  assert.equal(budget.mode(), 'all');
  advance(5000, { step: 31 });
  advance(31_000);
  assert.equal(budget.mode(), 'priority');
  advance(90_000);
  assert.equal(budget.mode(), 'all');
  advance(5000, { step: 31 });
  advance(180_000);
  assert.equal(budget.mode(), 'priority');
  budget.setFigureCount(48);
  budget.setFigureCount(49);
  advance(180_000);
  assert.equal(budget.reducedEffects(), true);
  assert.equal(budget.mode(), 'priority', 'roster changes preserve the third-drop lock');
  budget.reset();
  assert.equal(budget.mode(), 'all');
  assert.equal(budget.reducedEffects(), false);
});

test('dropping back under the roster cap still requires a calm recovery window', () => {
  const budget = createOverviewQuality();
  const advance = clock(budget);
  budget.setFigureCount(51);
  advance(60_000);
  assert.equal(budget.mode(), 'priority');
  budget.setFigureCount(50);
  assert.equal(budget.reducedEffects(), true);
  advance(35_000, { step: 500 });
  assert.equal(budget.mode(), 'priority', 'idle gaps do not count as calm recovery');
  advance(29_000);
  assert.equal(budget.mode(), 'priority');
  advance(1500);
  assert.equal(budget.mode(), 'all');
  assert.equal(budget.reducedEffects(), false);
});

test('hidden and unfocused time does not reduce detail or count toward recovery', () => {
  const budget = createOverviewQuality();
  const advance = clock(budget);
  advance(20_000, { step: 100, eligible: false });
  assert.equal(budget.mode(), 'all');
  advance(10_000, { triangles: overviewBudget.triangles + 1 });
  assert.equal(budget.mode(), 'priority');
  advance(40_000, { eligible: false });
  assert.equal(budget.mode(), 'priority');
});

test('priority keeps leads first and includes work, waits and blockers, within the figure budget', () => {
  const entries = new Map([
    ['quiet', { id: 'quiet', role: 'builder', pose: 'quiet' }],
    ['lead', { id: 'lead', role: 'lead', pose: 'asleep' }],
    ['work', { id: 'work', role: 'security', pose: 'working' }],
    ['wait', { id: 'wait', role: 'designer', pose: 'waiting' }],
    ['blocked', { id: 'blocked', role: 'checker', pose: 'quiet', attention: 'blocked' }],
  ]);
  assert.deepEqual(overviewSeats(entries, 'priority', () => true).map(({ id }) => id), ['lead', 'work', 'wait', 'blocked']);
  assert.equal(overviewSeats(entries, 'all', () => true).length, entries.size);
  for (let id = 0; id < 60; id++) entries.set(id, { id, role: 'crew', pose: 'working' });
  assert.equal(overviewSeats(entries, 'priority', () => true).length, 50);
});
