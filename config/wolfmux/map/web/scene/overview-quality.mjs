export const overviewBudget = {
  figures: 50, triangles: 1_500_000, calls: 925, textures: 112,
  slowWindowMs: 4500, maxFrameGapMs: 400, firstRecoveryMs: 30_000, secondRecoveryMs: 120_000,
};

export function createOverviewQuality() {
  let reducedEffects = false;
  let priority = false;
  let overCapacity = false;
  let drops = 0;
  let previous = null;
  let elapsed = 0;
  let slow = 0;
  let calm = 0;

  function resetSample() {
    previous = null;
    elapsed = slow = calm = 0;
  }

  function reset() {
    reducedEffects = false;
    priority = false;
    overCapacity = false;
    drops = 0;
    resetSample();
  }

  function setFigureCount(count) {
    const exceedsCapacity = count > overviewBudget.figures;
    if (exceedsCapacity === overCapacity) return;
    overCapacity = exceedsCapacity;
    resetSample();
    if (overCapacity) priority = true;
  }

  function observe(now, { eligible, period, triangles, calls, textures }) {
    if (!eligible) {
      resetSample();
      return;
    }
    const interval = previous === null ? 0 : now - previous;
    previous = now;
    // A single render after a gap is not a continuously running overview.
    if (interval <= 0 || interval > overviewBudget.maxFrameGapMs) {
      elapsed = slow = calm = 0;
      return;
    }
    const late = interval > period * 1.38 || triangles > overviewBudget.triangles ||
      calls > overviewBudget.calls || textures > overviewBudget.textures;
    if (priority) {
      if (overCapacity || drops >= 3) return;
      const calmLimit = drops < 2 ? overviewBudget.firstRecoveryMs : overviewBudget.secondRecoveryMs;
      calm = !late && interval <= period * 1.18 ? calm + interval : 0;
      if (calm >= calmLimit) {
        priority = false;
        resetSample();
      }
      return;
    }
    elapsed += interval;
    if (late) slow += interval;
    if (elapsed >= overviewBudget.slowWindowMs) {
      if (slow >= elapsed * .28) {
        if (reducedEffects) {
          priority = true;
          drops++;
        } else {
          reducedEffects = true;
        }
      }
      elapsed = slow = 0;
    }
  }

  return {
    observe, reset, setFigureCount,
    reducedEffects: () => reducedEffects || priority,
    mode: () => priority ? 'priority' : 'all',
  };
}

export function overviewSeats(seats, mode, visible) {
  const onScreen = [...seats.values()].filter(visible);
  if (mode === 'all') return onScreen;
  const leads = onScreen.filter(({ role }) => role === 'lead');
  const active = onScreen.filter(({ role, pose, attention }) =>
    role !== 'lead' && (pose === 'working' || pose === 'waiting' || attention === 'blocked'));
  return [...leads, ...active].slice(0, overviewBudget.figures);
}
