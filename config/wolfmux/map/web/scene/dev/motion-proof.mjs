// MAP_MOTION_PROOF=1 node config/wolfmux/map/web/scene/dev.mjs
// MAP_SNAPSHOT may point to an authorized captured snapshot. The default
// sample is tests/fixtures/map-motion.json. No live server or store is used.
import assert from 'node:assert/strict';
import { join } from 'node:path';

const sampleInterval = 500;
const samplesNeeded = 21;

export function installMotionCapture({ interval, needed }) {
  const frames = [];
  window.mapMotion = { frames, seaCount: 0 };
  let nextSample = null;
  let hiddenSea = [];
  window.mapMotionSample = ({ now, camera, renderer, world, agents }) => {
    if (frames.length >= needed) return;
    if (nextSample === null) {
      world.group.traverse((object) => {
        if (object.visible && object.material?.uniforms?.time) {
          hiddenSea.push(object);
          object.visible = false;
        }
      });
      window.mapMotion.seaCount = hiddenSea.length;
      nextSample = now + interval;
      return;
    }
    if (now < nextSample) return;
    nextSample += interval;
    const gl = renderer.getContext();
    const width = gl.drawingBufferWidth;
    const height = gl.drawingBufferHeight;
    const samples = {};
    for (const [id, { agent, state }] of agents) {
      const entity = world.agent(id);
      if (!entity?.object || state === 'stopped') continue;
      const center = entity.object.getWorldPosition(entity.object.position.clone());
      const feet = entity.bounds?.min.y ?? 0;
      const xs = [];
      const ys = [];
      for (const dx of [-0.85, 0.85]) {
        for (const dy of [0, 2.65]) {
          for (const dz of [-0.85, 0.85]) {
            const projected = center.clone().set(center.x + dx, feet + dy, center.z + dz).project(camera.camera);
            xs.push((projected.x + 1) * width / 2);
            ys.push((projected.y + 1) * height / 2);
          }
        }
      }
      const left = Math.max(0, Math.floor(Math.min(...xs)));
      const bottom = Math.max(0, Math.floor(Math.min(...ys)));
      const right = Math.min(width, Math.ceil(Math.max(...xs)));
      const top = Math.min(height, Math.ceil(Math.max(...ys)));
      if (right <= left || top <= bottom) continue;
      const pixels = new Uint8Array((right - left) * (top - bottom) * 4);
      gl.readPixels(left, bottom, right - left, top - bottom, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
      samples[id] = { state, role: agent.role, pixels, bounds: [left, bottom, right, top] };
    }
    frames.push({ now, samples });
    if (frames.length === needed) {
      for (const object of hiddenSea) object.visible = true;
      hiddenSea = [];
    }
  };
}

export const motionCaptureOptions = { interval: sampleInterval, needed: samplesNeeded };

export async function verifyMotion(page, output) {
  await page.waitForFunction((count) => window.mapMotion?.frames.length >= count,
    samplesNeeded, { timeout: 16_500 });
  const result = await page.evaluate(() => {
    const { frames, seaCount } = window.mapMotion;
    const required = Object.entries(frames[0].samples).filter(([, record]) => record.state === 'working');
    const groups = { working: [], quiet: [], asleep: [], unknown: [] };
    let invalidMasks = 0;
    let missingWorking = 0;
    let moved = false;
    for (let n = 1; n < frames.length; n += 1) {
      const before = frames[n - 1].samples;
      const after = frames[n].samples;
      for (const [id] of required) {
        if (!before[id] || !after[id] || after[id].state !== 'working') missingWorking += 1;
      }
      for (const [id, first] of Object.entries(before)) {
        const second = after[id];
        if (!second || first.bounds.some((value, i) => value !== second.bounds[i])) {
          if (first.state === 'working') invalidMasks += 1;
          continue;
        }
        let changed = 0;
        for (let i = 0; i < first.pixels.length; i += 4) {
          if (Math.max(
            Math.abs(first.pixels[i] - second.pixels[i]),
            Math.abs(first.pixels[i + 1] - second.pixels[i + 1]),
            Math.abs(first.pixels[i + 2] - second.pixels[i + 2]),
          ) > 24) changed += 1;
        }
        groups[first.state]?.push(changed);
        if (first.state === 'working' && changed >= 40) moved = true;
      }
    }
    const stats = Object.fromEntries(Object.entries(groups).map(([state, values]) => [state, {
      count: values.length,
      min: values.length ? Math.min(...values) : null,
      mean: values.length ? values.reduce((sum, x) => sum + x, 0) / values.length : null,
    }]));
    return {
      workingAgents: required.length, seaCount, invalidMasks, missingWorking, moved, stats,
      duration: frames.at(-1).now - frames[0].now,
    };
  });
  const { working, quiet, asleep, unknown } = result.stats;
  assert.ok(result.seaCount > 0, 'The proof must exclude the animated sea');
  assert.ok(result.duration >= 9900, 'The proof must cover ten seconds');
  assert.ok(result.workingAgents > 0 && working.count >= result.workingAgents * 10, 'Sample at least ten pairs per working agent');
  assert.equal(result.invalidMasks, 0, 'Sample stationary masks over the same actor positions');
  assert.equal(result.missingWorking, 0, 'Every working agent remains in the proof');
  assert.ok(working.min >= 40 && result.moved, `Working minimum was ${working.min} changed pixels`);
  if (quiet.count) assert.ok(quiet.mean < working.mean * 0.65, 'Quiet agents should change distinctly fewer pixels');
  console.log(`Motion proof 1440×900: ${result.workingAgents} working agents, ${working.count} comparisons, min ${working.min}, mean ${working.mean.toFixed(1)} changed pixels.`);
  console.log(`Quiet mean ${quiet.mean?.toFixed(1) ?? 'unobserved'}, asleep ${asleep.mean?.toFixed(1) ?? 'unobserved'}, unknown ${unknown.mean?.toFixed(1) ?? 'unobserved'}; sea and letters excluded.`);
  if (output) await page.screenshot({ path: join(output, 'motion-proof.png') });
}

export async function verifyHidden(page, requests) {
  await page.evaluate(() => {
    Object.defineProperty(document, 'hidden', { configurable: true, value: true });
    document.dispatchEvent(new Event('visibilitychange'));
  });
  const beforeFrames = await page.evaluate(() => window.mapFrames);
  const beforeRequests = requests();
  await page.waitForTimeout(1300);
  assert.equal(await page.evaluate(() => window.mapFrames), beforeFrames, 'A hidden tab draws zero frames');
  assert.equal(requests(), beforeRequests, 'A hidden tab sends zero API requests');
  await page.evaluate(() => {
    delete document.hidden;
    document.dispatchEvent(new Event('visibilitychange'));
  });
  console.log('Hidden-tab proof: 0 frames and 0 API requests.');
}
