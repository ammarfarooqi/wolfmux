// Counts what the page really does for `seconds`: animation callbacks, and those that drew.
// The same text runs in the app's window and in Chrome. It is the body of an async function.
const proto = WebGL2RenderingContext.prototype;
let draws = 0;
for (const name of ['drawElements', 'drawArrays', 'drawElementsInstanced', 'drawArraysInstanced', 'multiDrawElementsWEBGL']) {
  const original = proto[name];
  if (original) proto[name] = function (...args) { draws += 1; return original.apply(this, args); };
}
const canvas = document.querySelector('canvas');
const gaps = [];
let drawn = 0;
let calls = 0;
await new Promise((resolve) => {
  let start = null;
  let last = null;
  const step = (now) => {
    if (start === null) start = now;
    else gaps.push(now - last);
    last = now;
    if (draws) drawn += 1;
    calls += draws;
    draws = 0;
    if (now - start >= seconds * 1000) resolve();
    else requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
});
const elapsed = gaps.reduce((sum, gap) => sum + gap, 0);
const sorted = [...gaps].sort((a, b) => a - b);
const at = (part) => Number(sorted[Math.floor((sorted.length - 1) * part)].toFixed(1));
return JSON.stringify({
  seconds: Number((elapsed / 1000).toFixed(1)),
  fps: Number((gaps.length * 1000 / elapsed).toFixed(1)),
  drawnFps: Number((drawn * 1000 / elapsed).toFixed(1)),
  drawCallsPerFrame: Math.round(calls / Math.max(1, drawn)),
  medianMs: at(0.5), p95Ms: at(0.95), p99Ms: at(0.99), worstMs: at(1),
  over25ms: gaps.filter((gap) => gap > 25).length,
  canvas: canvas && [canvas.width, canvas.height],
  visible: document.visibilityState,
});
