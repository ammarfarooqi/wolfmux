import * as THREE from '../../vendor/three.module.min.js';

export const modelColors = Object.freeze({
  opus: '#a04328',
  fable: '#e5b347',
  sonnet: '#366777',
  haiku: '#7c62a4',
  gpt: '#167d66',
  other: '#68716e',
});

export const modelBadges = Object.freeze({
  opus: '◆', fable: '▲', sonnet: '●', haiku: '║', gpt: '✚', other: '■',
});

export const activityColors = Object.freeze({
  working:'#3d8c75', still:'#8b9b84', review:'#7688a6',
  blocked:'#b75f4f', approval:'#c39345', stopped:'#7b8186',
});

export function modelFamily(model) {
  const label = String(model ?? '').toLowerCase();
  if (/opus/.test(label)) return 'opus';
  if (/fable/.test(label)) return 'fable';
  if (/sonnet/.test(label)) return 'sonnet';
  if (/haiku/.test(label)) return 'haiku';
  if (/gpt|codex|\bsol\b|\bterra\b/.test(label)) return 'gpt';
  return 'other';
}

const paper = '#f4d7a5';
const ink = '#363b42';
const wood = '#a66c48';
const lightWood = '#cf9766';
const leather = '#785042';
const red = '#d25742';
const teal = '#438f8c';
const darkTeal = '#2d5865';
const linen = '#f7dfad';
const hands = new Map();
const bodies = new Map();
const stations = new Map();
const sleepers = new Map();
const material = new THREE.MeshStandardMaterial({
  flatShading: true, roughness: 0.86, vertexColors: true,
});
const boxShape = new THREE.BoxGeometry(1, 1, 1).toNonIndexed();
const roundShape = new THREE.IcosahedronGeometry(0.5, 1);
const tubeShape = new THREE.CylinderGeometry(0.5, 0.5, 1, 8).toNonIndexed();
const ringShape = new THREE.TorusGeometry(0.38, 0.075, 5, 12).toNonIndexed();
const floorRing = new THREE.RingGeometry(0.848, 1, 8).toNonIndexed();
const triangleShape = new THREE.CylinderGeometry(0.5, 0.5, 1, 3).toNonIndexed();
const shieldOutline = new THREE.Shape();
shieldOutline.moveTo(-0.48, 0.37);
shieldOutline.lineTo(0.48, 0.37);
shieldOutline.lineTo(0.44, -0.02);
shieldOutline.lineTo(0.30, -0.24);
shieldOutline.lineTo(0, -0.43);
shieldOutline.lineTo(-0.30, -0.24);
shieldOutline.lineTo(-0.44, -0.02);
shieldOutline.closePath();
const shieldShape = new THREE.ExtrudeGeometry(shieldOutline, { depth:1, bevelEnabled:false });
const color = new THREE.Color();
const matrix = new THREE.Matrix4();
const rotation = new THREE.Euler();
const orientation = new THREE.Quaternion();
const translation = new THREE.Vector3();
const dimension = new THREE.Vector3();
const point = new THREE.Vector3();

class Sculpture {
  constructor(rigged = false) {
    this.positions = [];
    this.colors = [];
    this.bone = 0;
    this.joints = rigged ? [] : null;
  }

  shape(shape, tint, x, y, z, width, height, depth, rx = 0, ry = 0, rz = 0) {
    const positions = shape.getAttribute('position');
    rotation.set(rx, ry, rz);
    matrix.compose(translation.set(x, y, z), orientation.setFromEuler(rotation), dimension.set(width, height, depth));
    color.set(tint);
    for (let i = 0; i < positions.count; i++) {
      point.fromBufferAttribute(positions, i).applyMatrix4(matrix);
      this.positions.push(point.x, point.y, point.z);
      this.colors.push(color.r, color.g, color.b);
      if (this.joints) this.joints.push(this.bone, 0, 0, 0);
    }
  }

  box(tint, ...values) { this.shape(boxShape, tint, ...values); }
  round(tint, ...values) { this.shape(roundShape, tint, ...values); }
  tube(tint, ...values) { this.shape(tubeShape, tint, ...values); }
  ring(tint, ...values) { this.shape(ringShape, tint, ...values); }
  triangle(tint, ...values) { this.shape(triangleShape, tint, ...values); }

  finish() {
    const geometry = new THREE.BufferGeometry();
    geometry.setAttribute('position', new THREE.Float32BufferAttribute(this.positions, 3));
    geometry.setAttribute('color', new THREE.Float32BufferAttribute(this.colors, 3));
    if (this.joints) {
      const weights = new Float32Array(this.joints.length);
      for (let i = 0; i < weights.length; i += 4) weights[i] = 1;
      geometry.setAttribute('skinIndex', new THREE.Uint16BufferAttribute(this.joints, 4));
      geometry.setAttribute('skinWeight', new THREE.Float32BufferAttribute(weights, 4));
    }
    geometry.computeVertexNormals();
    geometry.computeBoundingSphere();
    return geometry;
  }
}

function mesh(geometry) {
  const part = new THREE.Mesh(geometry, material);
  part.castShadow = true;
  part.receiveShadow = true;
  return part;
}

function badge(s, family, x, y, z) {
  s.box(ink, x, y, z, 0.19, 0.17, 0.022);
  z += 0.018;
  if (family === 'opus') s.box(paper, x, y, z, 0.094, 0.094, 0.021, 0, 0, Math.PI / 4);
  if (family === 'fable') s.triangle(paper, x, y, z, 0.139, 0.025, 0.148, Math.PI / 2, Math.PI);
  if (family === 'sonnet') s.tube(paper, x, y, z, 0.116, 0.022, 0.116, Math.PI / 2);
  if (family === 'haiku') {
    s.box(paper, x - 0.026, y, z, 0.029, 0.108, 0.023);
    s.box(paper, x + 0.026, y, z, 0.029, 0.108, 0.023);
  }
  if (family === 'gpt') {
    s.box(paper, x, y, z, 0.121, 0.04, 0.024);
    s.box(paper, x, y, z, 0.041, 0.12, 0.024);
  }
  if (family === 'other') s.box(paper, x, y, z, 0.097, 0.097, 0.022);
}

const skinTones = {
  opus: '#ce9879', fable: '#aa7356', sonnet: '#dfab86',
  haiku: '#b07a59', gpt: '#bc8663', other: '#deb98e',
};

const hairColors = ['#513c37','#463034','#735144','#372d32','#9a6041','#6f6359'];
const complexions = ['#aa7356','#c88d6b','#e0aa81','#925e4c','#e6bc94','#bf8b73'];
const details = ['#f4d7a5','#d18e5e','#75a3a0','#af8a9c'];

function styleFor(seed, family) {
  let hash = 2166136261;
  for (const letter of String(seed ?? family)) {
    hash = Math.imul(hash ^ letter.codePointAt(0), 16777619);
  }
  hash ^= hash >>> 16;
  hash = Math.imul(hash, 0x45d9f3b);
  hash ^= hash >>> 16;
  return {
    cut: (hash >>> 0) % 6,
    hair: hairColors[(hash >>> 8) % hairColors.length],
    skin: complexions[(hash >>> 16) % complexions.length],
    detail: details[(hash >>> 24) % details.length],
    accessory: (hash >>> 6) % 3,
    phase: (hash >>> 10) % 181,
  };
}

function hairShape(s, cut, tint, fitted) {
  s.round(tint, 0, 1.303, -0.035, fitted ? 0.677 + (cut % 3) * 0.022 : 0.699, fitted ? 0.427 : 0.465, 0.559);
  if (fitted) {
    const side = cut % 2 ? 1 : -1;
    s.round(tint, side * 0.248, 1.276, 0.133, 0.171, 0.14 + (cut % 3) * 0.027, 0.19);
    return;
  }
  if (cut === 0) s.round(tint, -0.156, 1.422, 0.164, 0.335, 0.144, 0.32, 0, 0, 0.35);
  if (cut === 1) {
    s.box(tint, 0, 1.449, 0.038, 0.492, 0.149, 0.37);
    s.box(tint, -0.014, 1.536, 0.019, 0.414, 0.068, 0.328);
  }
  if (cut === 2) {
    for (const x of [-0.226,-0.113,0,0.113,0.226]) {
      s.round(tint, x, 1.447 - 0.36 * Math.abs(x), 0.162, 0.247, 0.254, 0.303);
    }
  }
  if (cut === 3) {
    s.round(tint, 0.042, 1.518, -0.184, 0.306, 0.287, 0.324);
    s.tube('#e1a26a', 0.043, 1.51, -0.163, 0.27, 0.058, 0.24);
  }
  if (cut === 4) {
    for (const x of [-0.164,-0.004,0.155]) {
      s.round(tint, x, 1.397 - x * 0.33, 0.17, 0.21, 0.258, 0.22, 0, 0, -0.39);
    }
  }
}

function headwear(s, work) {
  if (work === 'code') {
    s.box(darkTeal, 0, 1.535, -0.04, 0.38, 0.051, 0.13);
    for (const side of [-1, 1]) {
      s.box(darkTeal, side * 0.243, 1.46, -0.04, 0.053, 0.20, 0.11, 0, 0, side * 0.43);
      s.round(darkTeal, side * 0.322, 1.223, 0.025, 0.137, 0.271, 0.218);
      s.round(teal, side * 0.366, 1.223, 0.025, 0.076, 0.179, 0.151);
    }
  }
  if (work === 'security') {
    s.round('#677a88', 0, 1.427, -0.015, 0.74, 0.38, 0.62);
    s.box(darkTeal, 0, 1.344, 0.198, 0.69, 0.088, 0.36);
    s.box(linen, 0, 1.422, 0.26, 0.096, 0.083, 0.035);
  }
  if (work === 'review' || work === 'reading') {
    const lenses = work === 'review' ? [0.117] : [-0.117, 0.117];
    for (const x of lenses) s.ring('#674e44', x, 1.191, 0.357, 0.223, 0.20, 0.24);
    if (work === 'reading') s.box('#674e44', 0, 1.198, 0.366, 0.08, 0.025, 0.038);
  }
  if (work === 'writing') {
    s.box('#e7ae53', -0.311, 1.33, 0.112, 0.076, 0.307, 0.076, -0.34, 0, 0.40);
    s.box(ink, -0.359, 1.452, 0.06, 0.068, 0.058, 0.063, -0.34, 0, 0.40);
  }
  if (work === 'design') {
    s.round('#c67153', 0.044, 1.448, -0.078, 0.755, 0.268, 0.574);
    s.tube(leather, 0.094, 1.587, -0.07, 0.080, 0.10, 0.080, 0.19, 0, -0.22);
  }
  if (work === 'mechanical') {
    s.box(leather, 0, 1.345, 0.232, 0.539, 0.093, 0.085);
    for (const side of [-1, 1]) {
      s.tube('#d6a461', side * 0.144, 1.357, 0.282, 0.209, 0.084, 0.183, Math.PI / 2);
      s.tube(teal, side * 0.144, 1.357, 0.327, 0.141, 0.025, 0.121, Math.PI / 2);
    }
  }
}

function bodyGeometry(family, isLead, isHuman, work, style) {
  const key = [family, isLead, isHuman, work, style.cut, style.skin, style.hair, style.accessory, style.detail].join('/');
  if (bodies.has(key)) return bodies.get(key);
  const s = new Sculpture(true);
  const outfit = modelColors[family];
  const skin = style.skin;
  for (const side of [-1, 1]) {
    s.bone = side < 0 ? 1 : 3;
    s.round('#635046', side * 0.17, 0.326, -0.011, 0.24, 0.277, 0.244);
    s.bone = side < 0 ? 2 : 4;
    s.box('#635046', side * 0.17, 0.187, -0.012, 0.211, 0.17, 0.219);
    s.round(ink, side * 0.17, 0.103, 0.09, 0.285, 0.205, 0.43);
    s.box(linen, side * 0.17, 0.119, 0.274, 0.138, 0.028, 0.015);
  }
  s.bone = 0;
  s.box(outfit, 0, 0.636, 0, isLead ? 0.60 : 0.52, 0.476, 0.39);
  s.box(outfit, 0, 0.495, 0.021, isLead ? 0.54 : 0.47, 0.231, 0.405);
  s.box(leather, 0, 0.427, 0.01, 0.49, 0.085, 0.435);
  s.box('#c79652', 0, 0.429, 0.245, 0.096, 0.09, 0.048);
  s.tube(skin, 0, 0.895, 0.018, 0.247, 0.21, 0.255);
  s.round(skin, 0, 1.165, 0.061, 0.69, 0.655, 0.64);
  hairShape(s, style.cut, style.hair, isLead || work === 'security' || work === 'design');
  for (const side of [-1, 1]) {
    s.round(skin, side * 0.305, 1.149, 0.057, 0.145, 0.176, 0.172);
    s.box('#403139', side * 0.117, 1.188, 0.355, 0.046, 0.057, 0.022);
    s.box('#c68068', side * 0.176, 1.101, 0.328, 0.074, 0.031, 0.022);
  }
  s.round(skin, 0, 1.129, 0.364, 0.093, 0.083, 0.115);
  s.box('#895b55', 0, 1.051, 0.345, 0.087, 0.018, 0.015);
  if (isLead) {
    s.box('#314e5d', 0, 1.467, 0.012, 0.657, 0.166, 0.54);
    s.box(linen, 0, 1.369, 0.339, 0.69, 0.052, 0.29);
    s.box('#f0b14c', 0, 1.418, 0.288, 0.123, 0.064, 0.045);
    for (const side of [-1, 1]) {
      s.box('#dfaf66', side * 0.24, 0.868, 0.022, 0.20, 0.049, 0.35);
      s.box(linen, side * 0.075, 0.814, 0.208, 0.073, 0.19, 0.028, 0, 0, side * 0.4);
    }
  }
  if (isHuman) {
    s.box(red, 0, 0.891, 0.133, 0.39, 0.096, 0.272);
    s.box(red, -0.089, 0.759, 0.239, 0.12, 0.238, 0.048, 0, 0, -0.22);
  }
  if (!isLead && !isHuman) headwear(s, work);
  if (style.accessory === 0) s.box(style.detail, -0.148, 0.711, 0.202, 0.065, 0.089, 0.035, 0, 0, -0.16);
  if (style.accessory === 1) s.tube(style.detail, -0.313, 1.064, 0.096, 0.063, 0.066, 0.067);
  if (style.accessory === 2) s.box(style.detail, -0.140, 0.764, 0.21, 0.144, 0.044, 0.036, 0, 0, -0.07);
  badge(s, family, 0.127, 0.719, 0.207);
  s.box(leather, 0.028, 0.635, -0.237, 0.425, 0.33, 0.236);
  s.box(ink, 0.234, 0.64, -0.241, 0.079, 0.287, 0.226);
  s.box(ink, 0.068, 0.64, -0.364, 0.276, 0.282, 0.041);
  const geometry = s.finish();
  bodies.set(key, geometry);
  return geometry;
}

function armGeometry(family, isLead, tool, skin) {
  const key = [family, isLead, tool, skin].join('/');
  if (hands.has(key)) return hands.get(key);
  const s = new Sculpture();
  s.round(isLead ? '#314e5d' : modelColors[family], 0, -0.127, 0, 0.275, 0.35, 0.285);
  s.box(linen, 0, -0.290, 0.01, 0.194, 0.078, 0.17);
  s.round(skin, 0, -0.378, 0.038, 0.239, 0.216, 0.221);
  if (tool === 'design') {
    s.box(wood, 0, -0.509, 0.10, 0.051, 0.44, 0.05, -0.27);
    s.box('#baaa82', 0, -0.689, 0.152, 0.065, 0.095, 0.062, -0.27);
    s.round(red, 0, -0.755, 0.170, 0.096, 0.137, 0.073);
  }
  const geometry = s.finish();
  hands.set(key, geometry);
  return geometry;
}

const gaugeShape = boxShape.clone();
gaugeShape.setAttribute('color', new THREE.Float32BufferAttribute(
  new Float32Array(gaugeShape.getAttribute('position').count * 3).fill(1), 3,
));
const gaugeCount = 22;
function token(gauge, index, tint, x = 0, y = 0, z = 0, w = 0, h = 0, d = 0) {
  transformToken(gauge, index, x, y, z, w, h, d);
  gauge.setColorAt(index, color.set(tint));
}

function transformToken(gauge, index, x = 0, y = 0, z = 0, w = 0, h = 0, d = 0, rz = 0) {
  matrix.compose(translation.set(x, y, z), orientation.setFromEuler(rotation.set(0, 0, rz)), dimension.set(w, h, d));
  gauge.setMatrixAt(index, matrix);
}

function rigBody(geometry) {
  const body = new THREE.SkinnedMesh(geometry, material);
  body.castShadow = true;
  body.receiveShadow = true;
  body.boundingSphere = new THREE.Sphere(new THREE.Vector3(0, 0.8, 0), 1.0);
  const root = new THREE.Bone();
  const joints = [root];
  for (const side of [-1, 1]) {
    const hip = new THREE.Bone();
    hip.position.set(side * 0.17, 0.421, 0);
    const knee = new THREE.Bone();
    knee.position.y = -0.173;
    hip.add(knee);
    root.add(hip);
    joints.push(hip, knee);
  }
  body.add(root);
  body.bind(new THREE.Skeleton(joints));
  return body;
}

export function createCharacter({ work = 'general', model, seed, isLead = false, isHuman = false, activity = 'still' } = {}) {
  const family = modelFamily(model);
  const style = styleFor(seed, family);
  const character = new THREE.Group();
  const puppet = new THREE.Group();
  character.add(puppet);
  const kind = isLead ? 'lead' : work;
  const body = rigBody(bodyGeometry(family, isLead, isHuman, kind, style));
  const leftArm = mesh(armGeometry(family, isLead, null, style.skin));
  const rightArm = mesh(armGeometry(family, isLead, kind === 'design' ? 'design' : null, style.skin));
  const gauge = new THREE.InstancedMesh(gaugeShape, material, gaugeCount);
  gauge.boundingSphere = new THREE.Sphere(new THREE.Vector3(0, 0.95, 0), 1.23);
  gauge.instanceMatrix.setUsage(THREE.DynamicDrawUsage);
  for (let i = 0; i < gaugeCount; i++) token(gauge, i, ink);
  const badgeColors = [
    red, paper, paper,
    paper, teal, wood,
    lightWood, paper,
    activityColors.approval, paper, paper,
    activityColors.review, activityColors.review, paper,
  ];
  for (const [i, tint] of badgeColors.entries()) {
    token(gauge, i + 8, tint);
  }
  leftArm.position.set(isLead ? -0.32 : -0.295, 0.808, 0.019);
  rightArm.position.set(isLead ? 0.32 : 0.295, 0.808, 0.019);
  puppet.add(body, leftArm, rightArm, gauge);
  character.userData.parts = { puppet, body, leftArm, rightArm, gauge };
  character.userData.work = kind;
  character.userData.phase = style.phase;
  setContext(character, null);
  pose(character, activity, 0);
  return character;
}

export function setContext(character, percent) {
  const { gauge } = character.userData.parts;
  const known = typeof percent === 'number' && Number.isFinite(percent);
  const amount = known ? Math.max(0, Math.min(100, percent)) : 0;
  const displayed = known ? amount : null;
  if (character.userData.context === displayed) return;
  character.userData.context = displayed;
  const tint = amount >= 85 ? '#ef654e' : '#83c0a6';
  const height = amount * 0.00209;
  token(gauge, 0, tint, 0.069, 0.535 + height / 2, -0.39, 0.235, height, 0.023);
  token(gauge, 1, tint, 0.277, 0.535 + height / 2, -0.238, 0.021, height, 0.165);
  for (let i = 2; i <= 7; i++) token(gauge, i, '#f3d9a7');
  if (!known) {
    const marks = [
      [0.068, 0.707, 0.086, 0.019], [0.102, 0.681, 0.019, 0.041],
      [0.071, 0.662, 0.076, 0.018], [0.045, 0.637, 0.02, 0.045],
      [0.045, 0.586, 0.024, 0.024],
    ];
    marks.forEach(([x, y, w, h], i) => token(gauge, i + 2, paper, x, y, -0.392, w, h, 0.02));
    token(gauge, 7, paper, 0.277, 0.635, -0.238, 0.025, 0.13, 0.018);
  }
  gauge.instanceMatrix.needsUpdate = true;
  gauge.instanceColor.needsUpdate = true;
}

const gestures = {
  code: [-0.91, -0.91, 0.18, 0.17, 7.0],
  review: [-0.61, -1.24, 0.13, 0.46, 3.2],
  security: [-1.10, -0.73, 0.10, 0.42, 3.9],
  reading: [-1.03, -0.99, 0.08, 0.31, 2.5],
  writing: [-1.13, -1.13, 0.27, 0.26, 8.4],
  design: [-0.71, -1.49, 0.04, 0.55, 3.3],
  mechanical: [-0.99, -1.28, 0.27, 0.61, 5.5],
  lead: [-1.12, -0.82, 0.12, 0.39, 3.4],
  general: [-0.67, -0.71, 0.10, 0.12, 3.5],
};

function heldObject(gauge, activity) {
  for (let i = 8; i < gaugeCount; i++) transformToken(gauge, i);
  if (activity === 'blocked') {
    transformToken(gauge, 8, 0, 1.82, 0.012, 0.27, 0.28, 0.10);
    transformToken(gauge, 9, 0, 1.86, 0.071, 0.041, 0.114, 0.027);
    transformToken(gauge, 10, 0, 1.767, 0.071, 0.041, 0.035, 0.027);
  }
  if (activity === 'review') {
    transformToken(gauge, 11, 0, 0.928, 0.475, 0.51, 0.29, 0.065);
    transformToken(gauge, 12, 0, 0.953, 0.511, 0.36, 0.047, 0.018);
    transformToken(gauge, 13, -0.043, 0.874, 0.511, 0.267, 0.031, 0.018);
    transformToken(gauge, 19, 0, 1.82, 0.015, 0.31, 0.174, 0.116);
    transformToken(gauge, 20, -0.071, 1.930, 0.015, 0.168, 0.077, 0.116);
    transformToken(gauge, 21, 0.018, 1.822, 0.079, 0.146, 0.034, 0.025);
  }
  if (activity === 'carrying') {
    transformToken(gauge, 14, 0, 0.928, 0.49, 0.51, 0.29, 0.28);
    transformToken(gauge, 15, 0, 0.928, 0.636, 0.092, 0.287, 0.017);
  }
  if (activity === 'approval') {
    transformToken(gauge, 16, 0, 1.835, 0.014, 0.228, 0.228, 0.108, Math.PI / 4);
    transformToken(gauge, 17, 0, 1.84, 0.073, 0.141, 0.037, 0.025);
    transformToken(gauge, 18, 0, 1.84, 0.074, 0.039, 0.132, 0.025);
  }
  gauge.instanceMatrix.needsUpdate = true;
}

const seatedWork = new Set(['code','review','reading','writing','general']);

export function pose(character, activity, seconds = 0, seed = character.userData.phase) {
  const { puppet, body, leftArm, rightArm, gauge } = character.userData.parts;
  const { work } = character.userData;
  const t = seconds + (Number(seed) || 0) * 0.19;
  const seated = activity === 'still' || (activity === 'working' && seatedWork.has(work));
  let bodyX = 0;
  let bodyY = 0;
  let lean = 0;
  let sway = 0;
  let leftLeg = 0;
  let rightLeg = 0;
  let kneeBend = 0;
  let left = -0.82;
  let right = -0.82;
  let armSpread = 0.045;
  switch (activity) {
    case 'working': {
      const [leftBase, rightBase, leftRange, rightRange, pace] = gestures[work] ?? gestures.general;
      left = leftBase + Math.sin(t * pace) * leftRange;
      right = rightBase + Math.sin(t * pace + 2.1) * rightRange;
      lean = -0.035 + Math.sin(t * pace * 0.5) * 0.035;
      break;
    }
    case 'blocked':
      left = -2.96;
      right = -2.96;
      armSpread = 0.42;
      break;
    case 'approval':
      left = -3.43;
      right = -0.29;
      armSpread = 0.25;
      break;
    case 'review':
      left = right = -1.86;
      break;
    case 'walking':
      left = -0.35 + Math.sin(t * 11) * 0.70;
      right = -0.35 - Math.sin(t * 11) * 0.70;
      leftLeg = -Math.sin(t * 11) * 0.69;
      rightLeg = -leftLeg;
      bodyY = Math.abs(leftLeg) * 0.077;
      sway = Math.sin(t * 11) * 0.053;
      break;
    case 'carrying':
      left = right = -1.83;
      leftLeg = -Math.sin(t * 10) * 0.39;
      rightLeg = -leftLeg;
      bodyY = Math.abs(leftLeg) * 0.063;
      break;
    case 'receiving': {
      const hop = Math.sin(Math.PI * Math.min(1, Math.max(0, seconds / 0.67)));
      bodyY = hop * 0.32;
      left = right = -1.1 - hop * 1.3;
      leftLeg = -hop * 0.47;
      rightLeg = hop * 0.36;
      break;
    }
    case 'stopped':
      left = right = -0.36;
      bodyX = 0.64;
      bodyY = 0.34;
      sway = Math.PI * 0.47;
      lean = 0.22;
      leftLeg = -0.40;
      rightLeg = -0.31;
      kneeBend = 0.64;
      break;
    default:
      left = -0.35;
      right = -0.42;
      bodyY = Math.sin(t * 1.15) * 0.010;
  }
  if (seated) {
    bodyY -= 0.147;
    leftLeg = rightLeg = -1.42;
    kneeBend = 1.42;
  }
  const [, leftHip, leftKnee, rightHip, rightKnee] = body.skeleton.bones;
  leftHip.rotation.x = leftLeg;
  rightHip.rotation.x = rightLeg;
  leftKnee.rotation.x = kneeBend;
  rightKnee.rotation.x = kneeBend;
  puppet.position.set(bodyX, bodyY, 0);
  puppet.rotation.set(lean, 0, sway);
  leftArm.rotation.set(left, 0, -armSpread);
  rightArm.rotation.set(right, 0, armSpread);
  if (character.userData.lastPose !== activity) {
    heldObject(gauge, activity);
    character.userData.lastPose = activity;
  }
}

function table(s, width = 1.43, center = 1.04, top = 0.637) {
  s.box(lightWood, 0, top, center, width, 0.112, 0.79);
  s.box(wood, 0, top - 0.091, center + 0.34, width - 0.13, 0.137, 0.16);
  for (const side of [-1, 1]) {
    for (const front of [-1, 1]) s.box(wood, side * (width / 2 - 0.13), 0.275, center + front * 0.28, 0.103, 0.55, 0.114);
  }
  s.box(leather, 0, 0.206, center + 0.26, width - 0.20, 0.083, 0.07);
}

function stool(s) {
  s.tube(leather, 0, 0.232, -0.133, 0.625, 0.105, 0.536);
  s.tube('#c39b73', 0, 0.274, -0.133, 0.601, 0.059, 0.506);
  for (const side of [-1, 1]) {
    s.box(wood, side * 0.19, 0.095, -0.11, 0.083, 0.19, 0.38, 0, 0, side * -0.15);
  }
}

function book(s, x, y, z, width, depth, tint, angle = 0) {
  s.box(tint, x, y, z, width, 0.111, depth, 0, angle);
  s.box(paper, x, y + 0.005, z + 0.03, width * 0.93, 0.071, depth * 0.93, 0, angle);
  s.box(tint, x, y + 0.061, z, width * 1.015, 0.028, depth, 0, angle);
}

const tools = {
  code(s) {
    table(s);
    s.box(darkTeal, 0.29, 0.736, 1.14, 0.55, 0.055, 0.37);
    s.box(darkTeal, 0.31, 0.839, 1.14, 0.19, 0.22, 0.19);
    s.box('#385769', 0.28, 1.12, 1.15, 0.95, 0.56, 0.19, -0.08, -0.18);
    s.box('#a8d7cf', 0.28, 1.13, 1.255, 0.806, 0.414, 0.04, -0.08, -0.18);
    for (let i = 0; i < 3; i++) s.box(i === 0 ? '#fff1b8' : teal, 0.17 + i * 0.046, 1.24 - i * 0.103, 1.294, 0.37 + i * 0.055, 0.031, 0.017, -0.08, -0.18);
    s.box(darkTeal, -0.17, 0.728, 0.688, 0.66, 0.050, 0.238);
    for (let i = -3; i <= 3; i++) s.box(linen, -0.17 + 0.084 * i, 0.76, 0.688, 0.05, 0.016, 0.146);
  },
  review(s) {
    table(s);
    s.box(leather, 0.03, 0.989, 1.16, 0.96, 0.75, 0.092, -0.58);
    s.box(paper, 0.03, 1.005, 1.209, 0.854, 0.657, 0.093, -0.58);
    for (let i = 0; i < 4; i++) s.box('#957c70', -0.09, 0.876 + 0.104 * i, 1.335 - 0.063 * i, 0.43, 0.022, 0.037);
    s.ring(darkTeal, 0.353, 1.141, 1.42, 0.75, 0.75, 0.45, 0.2, 0, -0.08);
    s.box(darkTeal, 0.528, 0.864, 1.406, 0.105, 0.433, 0.09, 0.12, 0, 0.56);
    s.box('#dfad60', 0.529, 0.856, 1.458, 0.055, 0.204, 0.022, 0.12, 0, 0.56);
  },
  security(s) {
    table(s);
    s.box(darkTeal, 0.02, 0.761, 1.08, 1.01, 0.155, 0.44);
    s.shape(shieldShape, darkTeal, 0.02, 1.12, 1.071, 1.08, 1, 0.156);
    s.shape(shieldShape, '#478e87', 0.02, 1.13, 1.228, 0.91, 0.834, 0.062);
    s.ring('#e5b669', 0.035, 1.251, 1.32, 0.56, 0.59, 0.44);
    s.box('#e5b669', 0.035, 1.121, 1.354, 0.399, 0.274, 0.135);
    s.box(darkTeal, 0.035, 1.132, 1.423, 0.060, 0.098, 0.022);
  },
  reading(s) {
    table(s);
    book(s, 0.43, 0.748, 1.26, 0.69, 0.48, teal, 0.10);
    book(s, 0.47, 0.879, 1.25, 0.57, 0.43, red, -0.19);
    book(s, 0.46, 1.010, 1.25, 0.62, 0.41, '#77884c', 0.13);
    book(s, 0.46, 1.141, 1.27, 0.47, 0.37, '#ae7a47', -0.13);
    s.box(red, -0.22, 0.902, 1.05, 1.02, 0.112, 0.62, -0.42);
    for (const side of [-1, 1]) {
      s.box(paper, -0.22 + side * 0.243, 0.974, 1.06, 0.475, 0.083, 0.57, -0.42, 0, side * -0.18);
      for (let i = 0; i < 3; i++) s.box('#ac8965', -0.22 + side * 0.248, 0.971 + i * 0.023, 0.86 + i * 0.092, 0.298, 0.016, 0.017, 0, 0, side * -0.18);
    }
  },
  writing(s) {
    table(s);
    s.box(darkTeal, -0.105, 0.817, 1.023, 1.14, 0.258, 0.64);
    s.box(teal, -0.105, 0.968, 1.10, 1.085, 0.17, 0.45);
    s.tube(ink, -0.105, 1.078, 1.24, 0.17, 1.09, 0.17, 0, 0, Math.PI / 2);
    s.box(paper, -0.093, 1.24, 1.287, 0.61, 0.424, 0.059, -0.19);
    for (let i = 0; i < 4; i++) s.box('#9e806b', -0.111, 1.34 - i * 0.074, 1.338 + i * 0.016, 0.43 - i * 0.06, 0.021, 0.016, -0.19);
    for (let i = -3; i <= 3; i++) {
      s.box(paper, -0.10 + i * 0.119, 0.958, 0.789, 0.071, 0.042, 0.076);
      s.box(paper, -0.10 + i * 0.126, 0.995, 0.892, 0.075, 0.038, 0.076);
    }
  },
  design(s) {
    for (const side of [-1, 1]) s.box(wood, side * 0.48 + 0.12, 0.745, 1.17, 0.12, 1.51, 0.13, -0.11, 0, side * 0.19);
    s.box(wood, 0.1, 0.56, 1.4, 0.111, 1.075, 0.095, 0.42);
    s.box(leather, 0.11, 1.089, 1.13, 1.14, 0.876, 0.102, -0.12);
    s.box(paper, 0.11, 1.089, 1.19, 0.98, 0.747, 0.08, -0.12);
    s.triangle(teal, 0.047, 1.013, 1.244, 0.69, 0.033, 0.49, Math.PI / 2, 0, 0.05);
    s.triangle('#7fa470', 0.31, 0.989, 1.245, 0.52, 0.029, 0.41, Math.PI / 2);
    s.tube(red, 0.329, 1.299, 1.239, 0.19, 0.029, 0.19, Math.PI / 2);
    s.box(wood, 0.12, 0.66, 1.15, 1.22, 0.10, 0.38);
    s.tube(teal, -0.45, 0.738, 1.17, 0.21, 0.16, 0.21);
  },
  mechanical(s) {
    table(s);
    s.box(red, -0.25, 0.888, 1.12, 0.88, 0.373, 0.57);
    s.box('#923d31', -0.25, 0.824, 1.433, 0.765, 0.095, 0.05);
    s.box(paper, -0.25, 0.857, 1.468, 0.17, 0.092, 0.055);
    s.box(leather, -0.25, 1.176, 1.14, 0.433, 0.062, 0.096);
    for (const side of [-1, 1]) s.box(leather, -0.25 + side * 0.184, 1.101, 1.14, 0.057, 0.16, 0.096);
    s.ring('#698486', 0.40, 1.092, 1.25, 0.81, 0.81, 0.51);
    for (let i = 0; i < 8; i++) {
      const angle = i * Math.PI / 4;
      s.box('#8fa4a3', 0.4 + Math.sin(angle) * 0.325, 1.092 + Math.cos(angle) * 0.325,
        1.25, 0.127, 0.144, 0.123, 0, 0, -angle);
    }
    s.box('#c3c7ad', 0.16, 0.738, 0.917, 0.097, 0.075, 0.56, 0, -0.65);
  },
  lead(s) {
    table(s, 1.60);
    s.box(paper, -0.109, 0.711, 1.0, 1.06, 0.046, 0.58);
    for (let i = 0; i < 4; i++) s.box(i === 0 ? teal : '#a68469', -0.12 + 0.11 * Math.sin(i), 0.739, 0.83 + i * 0.105, 0.63 - i * 0.097, 0.016, 0.039);
    s.tube(leather, 0.619, 1.165, 1.215, 0.072, 1.07, 0.072);
    s.box(red, 0.868, 1.514, 1.22, 0.51, 0.307, 0.064, 0, -0.10, -0.02);
    s.box(paper, 0.852, 1.517, 1.258, 0.12, 0.12, 0.023, 0, 0, Math.PI / 4);
    s.round('#d7a756', 0.619, 1.724, 1.215, 0.14, 0.14, 0.14);
  },
  general(s) {
    table(s);
    book(s, -0.15, 0.751, 1.04, 0.67, 0.48, '#a87c57', -0.1);
    s.tube('#8d9d72', 0.47, 0.803, 1.21, 0.235, 0.234, 0.238);
    s.ring('#8d9d72', 0.60, 0.828, 1.21, 0.24, 0.24, 0.25, 0, Math.PI / 2);
    s.tube(leather, 0.47, 0.921, 1.21, 0.169, 0.017, 0.172);
  },
};

function securityBadge(s) {
  s.box(darkTeal, -0.52, 0.64, 1.477, 0.33, 0.36, 0.076);
  s.ring('#f1ca78', -0.52, 0.695, 1.524, 0.237, 0.243, 0.35);
  s.box('#f1ca78', -0.52, 0.615, 1.538, 0.185, 0.145, 0.048);
  s.box(darkTeal, -0.52, 0.617, 1.57, 0.037, 0.056, 0.024);
}

export function createStation({ work = 'general', activity = 'still', secure = false } = {}) {
  const kind = Object.hasOwn(tools, work) ? work : 'general';
  const state = Object.hasOwn(activityColors, activity) ? activity : 'still';
  const key = 'station/' + kind + '/' + state + (secure ? '/secure' : '');
  if (!stations.has(key)) {
    const s = new Sculpture();
    s.shape(floorRing, '#d9c7a3', 0, 0.015, 0.576, 1.02, 1.038, 1, -Math.PI / 2);
    s.shape(floorRing, activityColors[state], 0, 0.021, 0.576, 0.986, 1.004, 1, -Math.PI / 2);
    stool(s);
    tools[kind](s);
    if (secure) securityBadge(s);
    stations.set(key, s.finish());
  }
  const group = new THREE.Group();
  group.add(mesh(stations.get(key)));
  group.userData = { work: kind, activity: state, secure, batchKey: key };
  return group;
}

export function createSleeper({ model } = {}) {
  const family = modelFamily(model);
  if (!sleepers.has(family)) {
    const s = new Sculpture();
    const tint = modelColors[family];
    s.shape(floorRing, activityColors.stopped, 0, 0.017, 0, 1.052, 0.518, 1, -Math.PI / 2);
    for (const side of [-1, 1]) {
      s.box(leather, side * 0.84, 0.361, 0, 0.11, 0.72, 0.13, 0, 0, side * -0.17);
      s.box(wood, side * 0.83, 0.065, 0, 0.25, 0.124, 0.76);
      s.box(paper, side * 0.73, 0.572, 0, 0.36, 0.073, 0.13, 0, 0, side * 0.47);
    }
    for (let i = -2; i <= 2; i++) {
      s.box(teal, i * 0.247, 0.269 + i * i * 0.036, 0, 0.286, 0.096, 0.60, 0, 0, i * 0.263);
      s.box(linen, i * 0.247, 0.259 + i * i * 0.036, 0.307, 0.286, 0.060, 0.043, 0, 0, i * 0.263);
    }
    s.round(linen, -0.463, 0.435, 0.019, 0.517, 0.222, 0.591);
    s.round(skinTones[family], -0.453, 0.55, 0.119, 0.479, 0.402, 0.437);
    s.round('#554642', -0.548, 0.604, 0.047, 0.351, 0.299, 0.328);
    s.box('#553e37', -0.471, 0.56, 0.327, 0.099, 0.023, 0.02, 0, 0, -0.16);
    s.round(skinTones[family], -0.266, 0.485, 0.268, 0.19, 0.129, 0.178);
    s.round(tint, 0.202, 0.385, 0.025, 0.85, 0.36, 0.557);
    s.round(ink, 0.590, 0.453, 0.095, 0.241, 0.173, 0.168);
    s.round(ink, 0.568, 0.457, -0.068, 0.241, 0.163, 0.168);
    for (const x of [-0.135, 0.11, 0.34]) s.box(paper, x, 0.418, 0.273, 0.060, 0.115, 0.026, 0, 0, 0.12);
    const geometry = s.finish();
    geometry.scale(1.12, 1.16, 1.06);
    sleepers.set(family, geometry);
  }
  const group = new THREE.Group();
  group.add(mesh(sleepers.get(family)));
  group.userData.batchKey = 'sleeper/' + family;
  return group;
}
