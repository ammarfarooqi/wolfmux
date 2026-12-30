import {
  AmbientLight, BoxGeometry, CylinderGeometry, DirectionalLight, Group, Mesh,
  MeshStandardMaterial, OctahedronGeometry,
} from '../vendor/three.module.min.js';

export const palette = {
  ink: '#242424',
  muted: '#555555',
  accent: '#235b70',
  danger: '#9b312c',
  markers: { blocked: '◆', lead_down: '▲', approval: '■', human_mail: '●' },
  ui: {
    foreground: '#242424',
    muted: '#555555',
    accent: '#235b70',
    danger: '#9b312c',
    background: '#f5f5f5',
    surface: '#ededed',
    border: '#a0a0a0',
  },
  surface: '#f5f5f5',
  border: '#a0a0a0',
  route: '#232323',
  teamRoute: '#666666',
};
export const background = '#d8d8d8';

export function lights() {
  const key = new DirectionalLight('#ffffff', 2.1);
  key.position.set(-12, 25, 10);
  return [new AmbientLight('#ffffff', 1.35), key];
}

function box(width, height, depth, color, x = 0, y = 0, z = 0) {
  const mesh = new Mesh(new BoxGeometry(width, height, depth), new MeshStandardMaterial({ color }));
  mesh.position.set(x, y, z);
  return mesh;
}

export function ground({ width, depth }) {
  return box(width, 0.22, depth, '#bdbdbd', 0, -0.36);
}

export function room({ width, depth, hub, parked, stopped }) {
  const group = new Group();
  const floor = hub ? '#e6edf0' : parked ? '#b1b1b1' : '#d4d4d4';
  group.add(box(width, 0.28, depth, floor, 0, -0.14));
  if (parked) {
    group.add(box(width - 1.2, 0.28, depth - 1.2, '#b6b6b6', 0, 0.02));
  } else {
    group.add(box(width, 0.64, 0.12, '#979797', 0, 0.32, -depth / 2));
    group.add(box(0.12, 0.64, depth, '#a7a7a7', -width / 2, 0.32));
    if (stopped) group.add(box(width - 1.5, 0.08, 2.2, '#bdbdbd', 0, 0.02, -depth / 2 + 1.15));
  }
  return group;
}

export function desk({ state, isHuman }) {
  const group = new Group();
  const color = state === 'running' || isHuman ? '#696969' : '#aaaaaa';
  group.add(
    box(1.12, 0.1, 0.49, color, 0, 0.55),
    box(0.07, 0.5, 0.31, color, -0.45, 0.25),
    box(0.07, 0.5, 0.31, color, 0.45, 0.25),
    box(0.34, 0.26, 0.07, color, 0, 0.73, -0.13),
  );
  return group;
}

export function character({ state, isLead, isHuman }) {
  const group = new Group();
  const color = state !== 'running' ? '#ababab' : isHuman ? '#235b70' : isLead ? '#303030' : '#565656';
  group.add(
    box(0.38, 0.46, 0.26, color, 0, 0.56),
    box(0.13, 0.33, 0.2, color, -0.105, 0.165),
    box(0.13, 0.33, 0.2, color, 0.105, 0.165),
  );
  const head = isLead ? new OctahedronGeometry(0.24)
    : isHuman ? new CylinderGeometry(0.16, 0.16, 0.28, 16)
      : new BoxGeometry(0.28, 0.28, 0.27);
  const headMesh = new Mesh(head, new MeshStandardMaterial({ color }));
  headMesh.position.y = 0.94;
  group.add(headMesh);
  if (state !== 'running') group.scale.setScalar(0.84);
  return group;
}

export function courier({ kind }) {
  const group = new Group();
  const color = kind === 'agent' ? '#b06c20' : palette.accent;
  const packet = new Mesh(new OctahedronGeometry(0.33), new MeshStandardMaterial({ color }));
  group.add(packet, box(0.34, 0.07, 0.3, '#f8e6b0', 0, -0.12));
  return group;
}
