const WIDTH = 1440;
const HEIGHT = 595;
const TOP = 117;
const TILE = 256;
const ATLAS_TILE = 320;
const ROW = { whale: 0, dragon: 1, lion: 2, courier: 3, artist: 4, engineer: 5, props: 6 };
const PORT = {
  open: [199, 422], in_progress: [545, 344], blocked: [813, 495],
  review: [966, 318], closed: [1302, 390], table: [426, 702],
};
const effects = {
  'whale.deliver': { duration: 1250, move: [[174, 165], [198, 260]] },
  'courier.pickup': { duration: 1180, move: [[272, 279], [448, 220]], courier: true },
  'dragon.block': { duration: 1100, move: [[730, 373], [777, 426]], courier: true },
  'bell.question': { duration: 1280, move: [[671, 481], [412, 497]], courier: true },
  'courier.return': { duration: 1180, move: [[682, 387], [573, 296]], courier: true },
  'lion.review': { duration: 1040, move: [[783, 278], [918, 283]], courier: true },
  'chest.coins': { duration: 1250, move: [[1083, 257], [1275, 240]], coins: true },
};

const ease = (fraction) => fraction * fraction * (3 - 2 * fraction);
const wave = (fraction) => Math.sin(Math.PI * fraction);

function point([start, curve, approach, end], fraction) {
  const rest = 1 - fraction;
  return start.map((value, axis) => rest ** 3 * value + 3 * rest ** 2 * fraction * curve[axis] +
    3 * rest * fraction ** 2 * approach[axis] + fraction ** 3 * end[axis]);
}

export function createParcelScene(host) {
  const document = host.ownerDocument;
  const window = document.defaultView;
  const stage = host.parentElement;
  const dialog = host.closest('dialog');
  const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
  const sea = document.createElement('img');
  sea.alt = '';
  sea.className = 'parcel-islands';
  sea.src = new URL('./islands.webp', import.meta.url).href;
  const canvas = document.createElement('canvas');
  canvas.width = WIDTH;
  canvas.height = HEIGHT;
  const transit = document.createElement('canvas');
  transit.width = WIDTH;
  transit.height = HEIGHT;
  transit.className = 'parcel-effects';
  transit.setAttribute('aria-hidden', 'true');
  const caption = document.createElement('div');
  caption.className = 'parcel-caption';
  caption.setAttribute('aria-hidden', 'true');
  host.append(sea, canvas);
  stage.append(transit, caption);

  const context = canvas.getContext('2d');
  const foreground = transit.getContext('2d');
  const atlas = new window.Image();
  let view;
  let stateKey;
  let frame;
  let start;
  let disposed = false;
  const queue = [];
  const visible = () => !disposed && !document.hidden && dialog?.open !== false;

  function oval(x, y, width, height, color, drawing = context) {
    drawing.beginPath();
    drawing.ellipse(x, y, width, height, 0, 0, 2 * Math.PI);
    drawing.fillStyle = color;
    drawing.fill();
  }

  function sprite(row, pose, x, y, scale = 1, angle = 0, drawing = context) {
    const width = TILE * scale;
    drawing.save();
    drawing.translate(x, y);
    drawing.rotate(angle);
    drawing.drawImage(atlas, Math.round(pose) * ATLAS_TILE, ROW[row] * ATLAS_TILE, ATLAS_TILE, ATLAS_TILE,
      -width / 2, -width / 2, width, width);
    drawing.restore();
  }

  function character(row, pose, x, y, scale = 1, lift = 0, angle = 0) {
    oval(x, y + 51 * scale, 42 * scale, 11 * scale, '#16283344');
    sprite(row, pose, x, y - lift, scale, angle);
  }

  function parcel(x, y, scale = 1.21, angle = 0, pose = 3, drawing = context) {
    sprite('props', pose, x, y + 6 * scale, scale, angle, drawing);
  }

  function glint(x, y, radius, drawing = context) {
    drawing.beginPath();
    drawing.moveTo(x, y - radius);
    drawing.quadraticCurveTo(x, y, x + radius, y);
    drawing.quadraticCurveTo(x, y, x, y + radius);
    drawing.quadraticCurveTo(x, y, x - radius, y);
    drawing.quadraticCurveTo(x, y, x, y - radius);
    drawing.fillStyle = '#fff5ab';
    drawing.fill();
  }

  function splash(progress, lift) {
    for (let index = 0; index < 24; index++) {
      const spread = ((index % 2) ? 1 : -1) * (25 + index % 7 * 10) * progress;
      const rise = (55 + index % 5 * 20) * 4 * progress * (1 - progress);
      oval(126 + spread, 351 - lift / 2 - rise + 24 * progress, 3, 4 + index % 4, '#d9faff');
    }
  }

  function coins(progress) {
    for (let index = 0; index < 22; index++) {
      const flight = Math.max(0, Math.min(1, progress * 1.6 - (index % 6) * .08));
      if (flight === 0 || flight === 1) continue;
      const x = PORT.closed[0] + Math.cos(index * 2.4) * (100 + index % 7 * 15) * flight;
      const y = PORT.closed[1] - (85 + index % 8 * 13) * 4 * flight * (1 - flight) + 51 * flight;
      const width = (4 + index % 7) * (.2 + .8 * Math.abs(Math.cos(flight * 11 + index)));
      oval(x, y, width, 8, '#c16a19', foreground);
      oval(x - 1, y - 1, width * .8, 6, '#ffcb3c', foreground);
    }
  }

  function draw(event, progress = 0) {
    if (!visible() || !context || !atlas.naturalWidth) return;
    const solo = view?.solo;
    const occupied = view?.occupied;
    const bump = wave(progress);
    const lift = event?.type === 'whale.deliver' ? 58 * bump : 0;
    const roar = event?.type === 'lion.review' ? bump : 0;
    const flap = event?.type === 'dragon.block' ? bump : 0;

    context.clearRect(0, 0, WIDTH, HEIGHT);
    context.save();
    context.translate(0, -TOP);
    oval(102, 394, 88, 13, '#16283344');
    sprite('whale', lift / 58 * 8, 114 + lift / 6, 382 - lift, 1.04, -.06 * bump);
    if (event?.type === 'whale.deliver' && progress < .93) splash(progress, lift);
    if (!solo) {
      character('props', 1, 286, 396);
      character('engineer', event?.type === 'courier.pickup' ? bump * 8 : 0, 487, 311);
      character('props', 0, 675, 325);
      character('props', 2, 910, 287);
    }
    if (solo || occupied?.has('in_progress')) {
      character('artist', event?.type === 'courier.return' ? bump * 8 : 0,
        solo ? 540 : 603, solo ? 293 : 303, solo ? 1.32 : 1.02);
    }
    character('lion', 8 * roar, 1047, 286, 1.06, 10 * roar);
    if (roar > .25) for (const offset of [-15, 0, 15]) glint(989 - 26 * roar, 275 + offset, 7);
    for (const stop of ['open', 'in_progress', 'review', 'blocked']) {
      if (occupied?.has(stop) && stop !== event?.to) {
        const [x, y] = stop === 'in_progress' && solo ? [660, 344] : PORT[stop];
        oval(x, y + 32, 32, 9, '#16283344');
        parcel(x, y, stop === 'blocked' ? 1.32 : 1.21, 0, stop === 'review' ? 4 : 3);
      }
    }
    character('dragon', 8 * flap, 915 - 49 * flap, 493, 1.12, 69 * flap, -.115 * flap);
    if (view?.bell && event?.type !== 'bell.question') {
      character('courier', 1, 448, 473, 1.07);
      parcel(479, 528, 1.11);
    }
    for (const [x, y, radius] of [[1243, 356, 9], [1338, 319, 12], [1370, 389, 9], [1273, 403, 8], [1349, 452, 8]]) {
      glint(x, y, radius);
    }
    context.restore();
    foreground?.clearRect(0, 0, WIDTH, HEIGHT);
    if (event && foreground) {
      foreground.save();
      foreground.translate(0, -TOP);
      drawEvent(event, progress);
      foreground.restore();
    }
  }

  function drawEvent(event, progress) {
    const effect = effects[event.type];
    const at = (stop) => stop === 'in_progress' && view?.solo ? [660, 344] : PORT[stop];
    const first = event.type === 'whale.deliver' ? [148, 330] : at(event.from) ?? PORT.open;
    const end = at(event.to);
    const [x, y] = point([first, ...effect.move, end], ease(progress));
    const fade = effect.coins || event.to === 'table' ? Math.min(1, (1 - progress) * 5) : 1;
    if (effect.courier && fade > .05) {
      const backwards = end[0] < first[0];
      sprite('courier', (backwards ? 7 : 2) + Math.sin(progress * 24), x, y - 57, fade, 0, foreground);
    }
    if (fade > .05) {
      glint(x - 23, y - 16, 8 * fade, foreground);
      parcel(x, y, 1.33 * fade, wave(progress) * (effect.coins ? 2.2 : .45), 3, foreground);
    }
    if (effect.coins) coins(progress);
  }

  function stop() {
    window.cancelAnimationFrame(frame);
    frame = start = undefined;
    queue.length = 0;
    caption.textContent = '';
    delete stage.dataset.ringing;
  }

  function tick(now) {
    frame = undefined;
    if (!visible() || motion.matches) {
      stop();
      draw();
      return;
    }
    const { event, label } = queue[0];
    if (start === undefined) {
      start = now;
      caption.textContent = label;
    }
    const progress = (now - start) / effects[event.type].duration;
    stage.toggleAttribute('data-ringing', event.type === 'bell.question' && progress > .65 && progress < 1);
    if (progress < 1) draw(event, progress);
    else {
      queue.shift();
      start = undefined;
      draw();
    }
    if (queue.length) frame = window.requestAnimationFrame(tick);
    else caption.textContent = '';
  }

  function visibilityChanged() {
    stop();
    draw();
  }

  atlas.addEventListener('load', () => draw(), { once: true });
  atlas.src = new URL('./cast.webp', import.meta.url).href;
  document.addEventListener('visibilitychange', visibilityChanged);
  motion.addEventListener('change', visibilityChanged);

  return {
    showState(model) {
      const occupied = new Set(model?.stops.filter(({ count }) => count > 0).map(({ key }) => key));
      view = { occupied, solo: stage.dataset.scope === 'agent', bell: Boolean(model?.waits.length) };
      const key = JSON.stringify([[...occupied], view.solo, view.bell]);
      if (key !== stateKey && frame === undefined) draw();
      stateKey = key;
    },
    playEvent(event, label) {
      if (!visible() || motion.matches || !context || !atlas.naturalWidth || !effects[event.type] || !PORT[event.to]) return false;
      queue.push({ event, label });
      frame ??= window.requestAnimationFrame(tick);
      return true;
    },
    stopEvents: visibilityChanged,
    dispose() {
      disposed = true;
      stop();
      document.removeEventListener('visibilitychange', visibilityChanged);
      motion.removeEventListener('change', visibilityChanged);
      host.replaceChildren();
      transit.remove();
      caption.remove();
    },
  };
}
