import { Mesh } from '../../vendor/three.module.min.js';
import { bake, ball, box, drum, group, hash } from './forms.js';

const roles = {
  human: [0xffcb66, 'hood', 'banner'],
  lead: [0xa653c8, 'captain', 'orders'],
  designer: [0xe95c8b, 'beret', 'brush'],
  reader: [0x91b940, 'hood', 'book'],
  reviewer: [0x5e64e9, 'monocle', 'lens'],
  operator: [0xd84938, 'goggles', 'wrench'],
  builder: [0xf2912f, 'hardhat', 'hammer'],
  security: [0x1e75ba, 'visor', 'shield'],
  checker: [0xe0bd35, 'dish', 'probe'],
  comms: [0x16a9a1, 'headset', 'envelope'],
  writer: [0xc1804c, 'crest', 'quill'],
  crew: [0x638fba, 'beanie', 'pencil'],
};
const badgeColors = { blocked: 0xff9c66, approval: 0xffd16b, review: 0xaedafa };
const boots = 0x23394b;
const skin = 0xf5cba8;
const gold = 0xffd36b;
const paper = 0xffefc7;
const steel = 0xc3e2eb;
const scale = 1.5;

function headgear(body, hat, color) {
  switch (hat) {
    case 'captain':
      box(body, boots, 0, 1.46, .055, .57, .12, .51);
      box(body, color, 0, 1.54, -.025, .43, .15, .38);
      for (const side of [-1, 1]) drum(body, gold, side * .16, 1.65, 0, .075, .21, .016, 5);
      break;
    case 'hardhat':
      ball(body, gold, 0, 1.47, 0, .31, .16, .29, 7);
      box(body, gold, 0, 1.40, .14, .61, .06, .41);
      break;
    case 'visor':
      ball(body, color, 0, 1.44, 0, .292, .23, .279, 6);
      box(body, boots, 0, 1.35, .24, .48, .12, .19);
      break;
    case 'monocle':
      drum(body, color, 0, 1.49, 0, .25, .16, .21, 6);
      ball(body, gold, .15, 1.28, .235, .104, .106, .046, 6);
      break;
    case 'beret':
      ball(body, color, -.08, 1.49, -.01, .32, .14, .28, 7);
      ball(body, gold, -.14, 1.61, 0, .049, .058, .044, 5);
      break;
    case 'hood':
      ball(body, color, 0, 1.42, -.10, .294, .281, .246, 6);
      drum(body, color, 0, 1.60, -.11, .185, .23, .024, 6);
      break;
    case 'goggles':
      drum(body, color, 0, 1.48, 0, .27, .14, .25, 6);
      for (const side of [-1, 1]) ball(body, steel, side * .13, 1.37, .239, .11, .092, .061, 6);
      break;
    case 'dish':
      drum(body, color, 0, 1.49, 0, .19, .18, .36, 7);
      drum(body, steel, 0, 1.61, 0, .055, .17, .05, 5);
      break;
    case 'headset':
      drum(body, boots, 0, 1.45, 0, .23, .09, .23, 6);
      for (const side of [-1, 1]) box(body, color, side * .25, 1.29, .02, .13, .20, .155);
      box(body, boots, .23, 1.22, .19, .07, .055, .31);
      break;
    case 'crest':
      drum(body, color, 0, 1.48, 0, .25, .14, .25, 6);
      box(body, paper, 0, 1.55, -.02, .095, .21, .37).rotation.x = -.28;
      break;
    default:
      drum(body, color, 0, 1.46, 0, .27, .14, .23, 6);
      break;
  }
}

function addTool(wrist, tool, color) {
  switch (tool) {
    case 'banner':
      box(wrist, steel, 0, -.27, .03, .055, .49, .06);
      box(wrist, color, .15, -.35, .03, .29, .18, .055);
      break;
    case 'orders':
    case 'book':
    case 'envelope':
      box(wrist, tool === 'book' ? color : paper, 0, -.23, .09, .27, .26, .062);
      box(wrist, gold, 0, -.23, .128, .19, .055, .029);
      break;
    case 'shield':
      box(wrist, color, 0, -.24, .105, .35, .39, .09);
      box(wrist, steel, 0, -.24, .166, .073, .30, .041);
      break;
    default: {
      const thin = ['quill', 'probe', 'pencil', 'brush'].includes(tool);
      box(wrist, thin ? gold : boots, 0, -.20, .015, thin ? .048 : .071, .26, .07);
      if (tool === 'lens') ball(wrist, steel, 0, -.345, .05, .15, .132, .06, 7);
      else if (tool === 'wrench') {
        for (const side of [-1, 1]) box(wrist, steel, side * .058, -.345, .025, .060, .13, .08).rotation.z = side * .30;
      } else box(wrist, tool === 'hammer' ? steel : color, 0, -.315, .015, thin ? .084 : .229, .12, .10);
      break;
    }
  }
}

function addArm(parent, outfit, side, pose, beckon, tool) {
  const raised = pose === 'waiting' && side === 1;
  const shoulder = group(parent, side * .35, raised ? 1.08 : .98, 0);
  box(shoulder, outfit, 0, raised ? -.20 : -.17, 0, .17, raised ? .40 : .34, .20);
  const wrist = group(shoulder, 0, raised ? -.40 : -.34, 0);
  box(wrist, skin, 0, -.075, 0, .13, .15, .14);
  shoulder.rotation.z = side * .12;
  if (pose === 'working') {
    shoulder.rotation.x = -.95;
    wrist.rotation.x = -.45;
    if (side === 1) addTool(wrist, tool, outfit);
  } else if (raised) {
    shoulder.rotation.x = -2.66 - beckon * .16;
    shoulder.rotation.z = .33;
    wrist.rotation.x = -.18 - beckon * .46;
  }
}

export function lightPlayers(material) {
  const geometries = new Map();

  function geometry(role, marker, pose, beckon = 0) {
    const key = [role, marker, pose, beckon].join('/');
    const [outfit, hat, tool] = roles[role];
    if (geometries.has(key)) return geometries.get(key);
    const model = group();
    const body = group(model);
    if (pose === 'asleep') {
      body.scale.y = .70;
      body.rotation.x = .39;
    }
    for (const side of [-1, 1]) {
      box(body, boots, side * .18, .24, 0, .26, .45, .32);
      addArm(body, outfit, side, pose, beckon, tool);
    }
    drum(body, outfit, 0, .73, 0, .36, .61, .30, 6);
    ball(body, skin, 0, 1.23, 0, .25, .29, .25, 6);
    for (const side of [-1, 1]) box(body, boots, side * .086, 1.27, .223, .050, .065, .022);
    headgear(body, hat, outfit);
    if (marker) drum(model, marker, 0, 1.73, 0, .14, .20, .14, 6);

    const shaped = bake(model, material).geometry;
    shaped.userData.sharedCast = true;
    geometries.set(key, shaped);
    return shaped;
  }

  function create(parent, id, state, angle, _surface, _seat, stationHeading = angle) {
    const { job, activity, attention } = state;
    const role = Object.hasOwn(roles, job) ? job : 'crew';
    const marker = badgeColors[attention] ?? badgeColors[activity];
    const pose = ['working', 'waiting', 'asleep'].includes(activity) ? activity : 'quiet';
    const waiting = pose === 'waiting';
    // Three shared meshes keep a beckon down to one draw and need no skeleton texture.
    const frames = waiting ? [0, 1, 2].map((step) => geometry(role, marker, pose, step)) : null;
    const mesh = new Mesh(frames?.[1] ?? geometry(role, marker, pose), material);
    parent.add(mesh);
    mesh.scale.setScalar(scale);
    mesh.rotation.y = waiting ? stationHeading + Math.PI * .74 : stationHeading;
    const offset = hash(id) % 100 / 16;
    let gesture = 0;
    const motion = {
      gesture(phase) { gesture = Math.sin(Math.PI * phase) * .18; },
      update(time, reduced) {
        const sway = time * (pose === 'working' ? 3.2 : 1.35) + offset;
        const resting = pose === 'asleep' ? .33 : 1;
        mesh.rotation.z = reduced ? 0 : (Math.sin(sway) * .045 + gesture) * resting;
        mesh.position.y = reduced ? 0 : Math.sin(sway) * .027 * resting;
        if (waiting) mesh.geometry = frames[reduced ? 1 : Math.round(1 + Math.sin(time * 2.85 + offset))];
        gesture *= .75;
      },
    };
    return { motion, width: 1.15 * scale, height: (marker ? 1.85 : pose === 'asleep' ? 1.35 : 1.8) * scale };
  }

  function dispose() {
    for (const geometry of geometries.values()) geometry.dispose();
    geometries.clear();
  }

  return { create, dispose };
}
