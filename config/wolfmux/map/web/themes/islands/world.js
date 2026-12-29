import * as THREE from '../../vendor/three.module.min.js';

export const palette = {
  paper: '#fff4d3', ink: '#243942', muted: '#516770', border: '#a5ac8a', accent: '#bd704a',
  sky: '#b6dee7', sun: '#fff1c8', bridge: '#c39161', rope: '#82654f',
};

const terrains = {
  harbour: ['#97b77f', '#627b78', '#b3ca86', '#608d65'],
  shipyard: ['#77a89e', '#457d80', '#abd2a8', '#337e71'],
  workshop: ['#d7b375', '#956e59', '#f4d399', '#ad804c'],
  library: ['#a1b979', '#76815c', '#c3cc88', '#7e985a'],
  watchtower: ['#91a4b2', '#606f87', '#bbc7cf', '#596c91'],
  garden: ['#a4bb80', '#6f8a72', '#bec78a', '#a36f9d'],
  'printing-house': ['#bcb687', '#8a795d', '#ded1a0', '#809455'],
  observatory: ['#91aabb', '#626e8a', '#b1bfcd', '#6592aa'],
};

const geometries = {
  box: new THREE.BoxGeometry(1, 1, 1),
  stone: new THREE.IcosahedronGeometry(1, 0),
  cloud: new THREE.IcosahedronGeometry(1, 1),
  flat: new THREE.CylinderGeometry(1, 1, 1, 7),
  taper: new THREE.CylinderGeometry(0.22, 1, 1, 7),
  pine: new THREE.ConeGeometry(1, 1, 7),
};
const surfaceMaterial = new THREE.MeshStandardMaterial({
  vertexColors: true, flatShading: true, roughness: 0.96, side: THREE.DoubleSide,
});
const propMaterial = new THREE.MeshStandardMaterial({ flatShading: true, roughness: 0.94 });
const cloudMaterial = new THREE.MeshStandardMaterial({ flatShading: true, roughness: 1 });
const trailMaterial = new THREE.MeshBasicMaterial();
const highlight = (value, lightness) => new THREE.Color(value).offsetHSL(0, 0, lightness);

function random(seed) {
  let value = Number(seed) >>> 0;
  return () => {
    value = (Math.imul(value, 1664525) + 1013904223) >>> 0;
    return value / 4294967296;
  };
}

function seedFor(text) {
  let value = 2166136261;
  for (const char of String(text)) value = Math.imul(value ^ char.charCodeAt(0), 16777619);
  return value >>> 0;
}

function clockLight(hour = 9) {
  const angle = (Number(hour) - 6) / 12 * Math.PI;
  const day = THREE.MathUtils.smoothstep(Math.sin(angle), -0.21, 0.44);
  return { angle, day };
}

export function background(hour = 9) {
  const { day } = clockLight(hour);
  const top = new THREE.Color('#17233c').lerp(new THREE.Color('#f9eccd'), day).getStyle();
  const middle = new THREE.Color('#4b6085').lerp(new THREE.Color('#dcefe8'), day).getStyle();
  const lower = new THREE.Color('#29375c').lerp(new THREE.Color('#85c6df'), day).getStyle();
  return `radial-gradient(ellipse at 12% 2%, ${top}, transparent 61%), linear-gradient(165deg, ${middle} 17%, ${lower} 100%)`;
}

export function lights(hour = 9) {
  const group = new THREE.Group();
  const { angle, day } = clockLight(hour);
  const sky = new THREE.Color('#a1bce9').lerp(new THREE.Color('#fff6e1'), day);
  const sunColor = new THREE.Color('#9db5f6').lerp(new THREE.Color(palette.sun), day);
  group.add(new THREE.HemisphereLight(sky, '#839dab', 1.15 + day * 0.85));
  const sun = new THREE.DirectionalLight(sunColor, 0.8 + day * 2.3);
  sun.position.set(-63 * Math.cos(angle), 19 + Math.max(0, Math.sin(angle)) * 43, -40);
  sun.castShadow = true;
  sun.shadow.mapSize.set(4096, 4096);
  Object.assign(sun.shadow.camera, { left: -101, right: 101, top: 101, bottom: -101, near: 1, far: 231 });
  sun.shadow.normalBias = 0.036;
  sun.shadow.radius = 3;
  sun.shadow.intensity = 0.57;
  group.add(sun);
  return group;
}

function instances() {
  const batches = new Map();
  return {
    add(shape, color, x, y, z, sx, sy, sz, pitch = 0, yaw = 0, roll = 0) {
      if (!batches.has(shape)) batches.set(shape, []);
      batches.get(shape).push({ color, x, y, z, sx, sy, sz, pitch, yaw, roll });
    },
    finish(parent, { material = propMaterial, shadow = true } = {}) {
      const transform = new THREE.Object3D();
      const ink = new THREE.Color();
      for (const [shape, records] of batches) {
        const batch = new THREE.InstancedMesh(geometries[shape], material, records.length);
        batch.castShadow = shadow;
        batch.receiveShadow = shadow;
        records.forEach((record, index) => {
          transform.position.set(record.x, record.y, record.z);
          transform.scale.set(record.sx, record.sy, record.sz);
          transform.rotation.set(record.pitch, record.yaw, record.roll);
          transform.updateMatrix();
          batch.setMatrixAt(index, transform.matrix);
          batch.setColorAt(index, ink.set(record.color));
        });
        batch.computeBoundingSphere();
        parent.add(batch);
      }
      return parent;
    },
  };
}

export function ground() {
  const sea = new THREE.Group();
  const add = instances();
  const rng = random(7391);
  const rows = [-69, -45, -16, 15, 43, 68, 96];
  for (const z of rows) {
    for (let index = 0; index < 20; index++) {
      const x = (index - 9.5) * 10 + (rng() - 0.5) * 18;
      const level = -26 - rng() * 10;
      const color = highlight(rng() > 0.6 ? '#deeef0' : '#f5f5ec', (rng() - 0.5) * 0.08);
      add.add('cloud', color, x, level, z + (rng() - 0.5) * 23, 4 + rng() * 9, 1.3 + rng() * 2.9,
        3.2 + rng() * 6.7, 0, rng() * Math.PI, 0);
    }
  }
  return add.finish(sea, { material: cloudMaterial, shadow: false });
}

const point = (x, z, y = 0) => new THREE.Vector3(x, y, z);

export function layoutHints({ isHub = false, runningCount = 0, stoppedCount = 0, kind = 'garden' } = {}) {
  const scale = 1.7;
  const sleeperScale = 1.12;
  const columns = Math.min(6, Math.max(3, Math.ceil(Math.sqrt(runningCount * 1.09))));
  const rows = Math.ceil(runningCount / columns);
  const rx = Math.min(21, Math.max(15, 11.5 + columns * 1.58, stoppedCount > 15 ? 19.0 : 0));
  const rz = Math.min(18, Math.max(13.4, 12.1 + rows * 1.72));
  const landmark = point(0, -rz * 0.52);
  const lighthouse = point(1, -rz * 0.54);
  const board = point(-rx * 0.49, -rz * 0.66);
  const pile = point(rx * 0.47, -rz * 0.42);
  const human = point(-4.0, -rz * 0.22);
  const stationWidth = columns > 4 ? 5.65 : 6.0;
  const rowGap = Math.min(columns <= 4 ? 8.25 : 7.6, (rz * 1.01) / Math.max(2, rows - 1));
  const stations = [];
  const sleepers = [];
  for (let index = 0; index < runningCount; index++) {
    const row = Math.floor(index / columns);
    const count = Math.min(columns, runningCount - row * columns);
    const x = (index % columns - (count - 1) / 2) * stationWidth;
    const z = (rows <= 1 ? 4.1 : rows === 2 ? -1.5 : -4.9) + row * rowGap;
    stations.push(point(x + (row % 2) * 0.4, z));
  }
  const perBank = Math.ceil(stoppedCount / 2);
  const bankRows = Math.min(5, perBank);
  for (let index = 0; index < stoppedCount; index++) {
    const side = index < perBank ? -1 : 1;
    const local = index % perBank;
    const band = Math.floor(local / bankRows);
    const row = local % bankRows;
    const z = 1.3 + (row - (bankRows - 1) / 2) * 2.7;
    const shore = rx * Math.sqrt(1 - (z / rz) ** 2);
    const x = side * (shore * 0.93 - 1.25 - band * 2.58);
    sleepers.push(point(x, z));
  }
  if (isHub || kind === 'harbour') landmark.set(rx * 0.43, 0, -rz * 0.64);
  return { rx, rz, scale, sleeperScale, landmark, lighthouse, board, pile, human, stations, sleepers };
}

function makeRock(rx, rz, colors, rng) {
  const geometry = new THREE.BufferGeometry();
  const positions = [];
  const inks = [];
  const count = 18;
  const height = 8.3 + rx * 0.14;
  const radius = Array.from({ length: count }, () => 0.92 + rng() * 0.13);
  const levels = [
    [1, 0, 0, 0], [0.98, -0.78, 0, 0], [0.83, -height * 0.31, 0.03, 0.05],
    [0.62, -height * 0.65, -0.07, 0.03], [0.21, -height, 0.06, 0.04],
  ].map(([scale, y, ox, oz], ring) =>
    radius.map((factor, index) => {
      const angle = 2 * Math.PI * index / count + (ring % 2) * 0.065;
      return [rx * (Math.cos(angle) * factor * scale + ox), y + (ring > 1 ? (rng() - 0.5) * 2.6 : 0),
        rz * (Math.sin(angle) * factor * scale + oz)];
    }));
  const turf = levels[0];
  const inner = turf.map(([x, , z]) => [x * 0.55, 0, z * 0.55]);
  const tip = [rx * 0.09, -height * 1.15, rz * 0.025];

  function triangle(a, b, c, color) {
    positions.push(...a, ...b, ...c);
    for (let index = 0; index < 3; index++) inks.push(color.r, color.g, color.b);
  }
  for (let index = 0; index < count; index++) {
    const next = (index + 1) % count;
    triangle([0, 0, 0], inner[next], inner[index], highlight(colors[0], (rng() - 0.5) * 0.04));
    triangle(inner[index], inner[next], turf[next], highlight(colors[0], (rng() - 0.5) * 0.10));
    triangle(inner[index], turf[next], turf[index], highlight(colors[0], (rng() - 0.5) * 0.10));
    for (let ring = 0; ring < levels.length - 1; ring++) {
      const [a, b] = [levels[ring][index], levels[ring][next]];
      const [c, d] = [levels[ring + 1][index], levels[ring + 1][next]];
      const base = ring ? colors[1] : colors[0];
      const dark = ring ? (ring - 1) * -0.036 + 0.036 : -0.083;
      triangle(a, b, d, highlight(base, dark + (rng() - 0.5) * 0.14));
      triangle(a, d, c, highlight(base, dark + (rng() - 0.5) * 0.18));
    }
    triangle(levels[4][index], levels[4][next], tip, highlight(colors[1], -0.11));
  }
  geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
  geometry.setAttribute('color', new THREE.Float32BufferAttribute(inks, 3));
  geometry.computeVertexNormals();
  return geometry;
}

function plant(props, kind, colors, x, z, scale, rng) {
  const upright = ['harbour', 'shipyard', 'library', 'garden', 'printing-house'].includes(kind);
  const pine = kind === 'shipyard' || kind === 'printing-house';
  if (!upright) {
    props.add('stone', colors[3], x, 0.61 * scale, z, 1.1 * scale, 1.24 * scale, 0.80 * scale, 0, rng() * 3, -0.3);
    props.add('stone', colors[2], x + scale * 0.84, 0.32 * scale, z + 0.24, 0.58 * scale, 0.75 * scale, 0.49 * scale, 0, rng() * 3, 0.3);
    return;
  }
  props.add('taper', '#796048', x, 0.7 * scale, z, 0.20 * scale, 1.6 * scale, 0.20 * scale);
  if (pine) {
    for (let layer = 0; layer < 3; layer++) {
      const radius = (1.2 - layer * 0.23) * scale;
      props.add('pine', highlight(colors[3], layer * 0.035), x, (1.24 + layer * 0.7) * scale, z, radius, 1.58 * scale, radius, 0, layer * 0.45);
    }
    return;
  }
  props.add('stone', colors[3], x, 1.74 * scale, z, 1.2 * scale, 1.09 * scale, 0.94 * scale, 0, rng() * 3);
  props.add('stone', highlight(colors[3], 0.11), x + 0.54 * scale, 1.94 * scale, z + 0.28 * scale,
    0.71 * scale, 0.70 * scale, 0.64 * scale, 0, rng() * 3);
  if (kind === 'garden' || kind === 'library') {
    for (let index = 0; index < 4; index++) {
      const angle = index * 1.57 + 0.4;
      props.add('stone', kind === 'garden' ? '#e6afbb' : '#e7a84f', x + Math.cos(angle) * scale * 0.8,
        (1.60 + rng() * 0.9) * scale, z + Math.sin(angle) * scale * 0.8, 0.19 * scale, 0.18 * scale, 0.20 * scale);
    }
  }
}

export function room({ rx = 16, rz = 14, kind = 'garden', seed = kind } = {}) {
  const island = new THREE.Group();
  const colors = terrains[kind] || terrains.garden;
  const rng = random(seedFor(seed));
  const rock = new THREE.Mesh(makeRock(rx, rz, colors, rng), surfaceMaterial);
  rock.castShadow = true;
  rock.receiveShadow = true;
  island.add(rock);

  const props = instances();
  const groves = [[-0.77, -0.47], [-0.62, -0.72], [0.51, -0.73], [0.73, -0.50]];
  if (kind !== 'harbour') groves.push([-0.28, -0.87], [0.28, -0.84]);
  for (const [u, v] of groves) plant(props, kind, colors, rx * u, rz * v, 0.73 + rng() * 0.38, rng);

  for (let index = 0; index < 29; index++) {
    const angle = rng() * 2 * Math.PI;
    const ring = 0.85 + rng() * 0.052;
    const height = 0.08 + rng() * 0.31;
    props.add('stone', highlight(colors[2], (rng() - 0.5) * 0.25), rx * ring * Math.cos(angle), height * 0.22,
      rz * ring * Math.sin(angle), 0.25 + rng() * 0.46, height, 0.25 + rng() * 0.24, 0, rng() * 6.3);
  }
  return props.finish(island);
}

function beam(props, start, end, radius, material) {
  const delta = end.clone().sub(start);
  const midpoint = start.clone().addScaledVector(delta, 0.5);
  const rotation = new THREE.Euler().setFromQuaternion(
    new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0, 1, 0), delta.clone().normalize()),
  );
  props.add('flat', material, midpoint.x, midpoint.y, midpoint.z, radius, delta.length(), radius,
    rotation.x, rotation.y, rotation.z);
}

export function bridge(from, to) {
  const root = new THREE.Group();
  const a = from.clone();
  const b = to.clone();
  const span = Math.max(0.01, a.distanceTo(b));
  const side = b.clone().sub(a).setY(0).normalize();
  side.set(side.z, 0, -side.x);
  const sag = Math.min(2.1, span * 0.12);
  const width = 1.65;
  const count = Math.max(4, Math.ceil(span / 0.58));
  const yaw = Math.atan2(b.x - a.x, b.z - a.z);
  const at = (t, edge = 0, lift = 0) => {
    const result = a.clone().lerp(b, t).addScaledVector(side, edge);
    result.y += lift - Math.sin(t * Math.PI) * sag;
    return result;
  };

  const pieces = instances();
  for (let index = 0; index <= count; index++) {
    const t = index / count;
    const p = at(t);
    const pitch = Math.atan2(sag * Math.PI * Math.cos(t * Math.PI), span);
    pieces.add('box', highlight(palette.bridge, (index % 3) * 0.021), p.x, p.y, p.z,
      width, 0.16, span / count * 0.9, pitch * Math.cos(yaw), yaw, -pitch * Math.sin(yaw));
    if (index !== 0 && index !== count && index % 4 !== 0) continue;
    for (const edge of [-width / 2, width / 2]) {
      const post = at(t, edge, 0.44);
      pieces.add('flat', palette.rope, post.x, post.y, post.z, 0.075, 0.91, 0.075);
      pieces.add('stone', palette.paper, post.x, post.y + 0.47, post.z, 0.092, 0.10, 0.092);
    }
  }
  for (const edge of [-width / 2, width / 2]) {
    for (let index = 0; index < count; index++) {
      for (const height of [0.31, 0.73]) {
        beam(pieces, at(index / count, edge, height), at((index + 1) / count, edge, height), 0.043, palette.rope);
      }
    }
  }
  root.userData.curve = new THREE.CatmullRomCurve3(Array.from({ length: 9 }, (_, index) => at(index / 8, 0, 0.08)));
  return pieces.finish(root);
}

export function decorateCourier(courier) {
  if (courier.userData.flightTrail) return courier;
  const trail = new THREE.Group();
  const dashes = instances();
  for (const [index, length] of [0.88, 0.64, 0.4].entries()) {
    const z = -1.50 - index * 0.69;
    dashes.add('stone', '#294953', -0.32, -0.08, z, 0.10 - index * 0.016, 0.075, length * 0.5);
    dashes.add('stone', '#4b726f', 0.28, -0.11, z + 0.19, 0.07 - index * 0.011, 0.062, length * 0.36);
  }
  dashes.finish(trail, { material: trailMaterial, shadow: false });
  courier.userData.flightTrail = trail;
  courier.add(trail);
  return courier;
}
