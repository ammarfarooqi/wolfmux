export const lightBudget = {
  idle: { fps: 10, triangles: 220_000, calls: 100 },
  active: { fps: 30, triangles: 245_000, calls: 125 },
  unfocused: { fps: 5 },
  hidden: { fps: 0 },
  textures: 8,
};
export const fullBudget = { focused: 60, unfocused: 15, hidden: 0 };

function maxFrames(mode, document, active, powerSaving) {
  const hidden = document.visibilityState === 'hidden' || document.hidden;
  const focused = document.hasFocus();
  if (mode === 'full') {
    if (focused && !hidden && powerSaving) return lightBudget.active.fps;
    return fullBudget[hidden ? 'hidden' : focused ? 'focused' : 'unfocused'];
  }
  return lightBudget[hidden ? 'hidden' : !focused ? 'unfocused' : active ? 'active' : 'idle'].fps;
}

export function createFrameScheduler(draw, { mode, active, document, now = () => performance.now(),
  powerSaving = () => false, request = requestAnimationFrame, cancelRequest = cancelAnimationFrame,
  delay = setTimeout, cancelDelay = clearTimeout }) {
  let last = -Infinity;
  let frame = null;
  let timer = null;
  let wakeAt = Infinity;

  function remaining(time) {
    const fps = maxFrames(mode(), document, active(), powerSaving());
    // rAF timestamps can round an otherwise on-time refresh down by a fraction of a millisecond.
    return fps ? Math.max(0, last + 1000 / fps - time - .15) : Infinity;
  }

  function cancel() {
    if (frame !== null) cancelRequest(frame);
    if (timer !== null) cancelDelay(timer);
    frame = timer = null;
    wakeAt = Infinity;
  }

  function paint(timestamp) {
    frame = null;
    const time = Number.isFinite(timestamp) ? timestamp : now();
    if (remaining(time) > 0) {
      invalidate();
      return;
    }
    const fps = maxFrames(mode(), document, active(), powerSaving());
    // An early rounded timestamp never moves the next deadline earlier.
    last = Math.max(time, last + 1000 / fps);
    draw(timestamp);
  }

  function invalidate() {
    if (frame !== null) return;
    const time = now();
    const wait = remaining(time);
    if (!Number.isFinite(wait)) return;

    // Wake just ahead of the deadline so the next display frame can paint.
    const lead = 16;
    if (wait <= lead + .01) {
      cancel();
      frame = request(paint);
    } else if (time + wait - lead < wakeAt) {
      cancel();
      wakeAt = time + wait - lead;
      timer = delay(() => {
        timer = null;
        wakeAt = Infinity;
        invalidate();
      }, wait - lead);
    }
  }

  return { invalidate, cancel };
}
