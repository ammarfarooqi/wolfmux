import {T,compact,weld} from './forge.js';
import {palette} from './finish.js';
import {metals} from './beast-shapes.js';

const samples = new Map();
let materials;

function prune(root) {
  for (const child of [...root.children]) {
    prune(child);
    if (!child.isBone && !child.isMesh && !child.children.length) child.removeFromParent();
  }
}

function template(shape, light) {
  // The same geometry is shared by every live instance of this species and LOD.
  if (!samples.has(shape)) samples.set(shape, new Map());
  const variants = samples.get(shape);
  if (variants.has(light)) return variants.get(light);
  materials ??= metals(palette());
  const make = light ? compact(colors => shape(colors, true)) : shape;
  const root = make(materials);
  const mesh = weld(root);
  prune(root);
  const sample = {root, mesh, refs: 0, bounds: new Map()};
  variants.set(light, sample);
  return sample;
}

function release(shape, light, sample) {
  if (--sample.refs > 0) return;
  const variants = samples.get(shape);
  variants.delete(light);
  if (!variants.size) samples.delete(shape);
  sample.mesh.geometry.dispose();
  sample.mesh.skeleton.dispose();
  if (samples.size) return;

  const maps = new Set();
  for (const material of new Set(Object.values(materials).flat())) {
    if (material.map) maps.add(material.map);
    if (material.normalMap) maps.add(material.normalMap);
    material.dispose();
  }
  for (const map of maps) map.dispose();
  materials = undefined;
}

export function rig(shape, light = false) {
  const sample = template(shape, light);
  const object = new T.Group();
  const root = sample.root.clone();
  object.add(root);
  const parts = {};
  let mesh;
  root.traverse(node => {
    if (node.isBone) parts[node.name] = node;
    if (node.isSkinnedMesh) mesh = node;
  });
  const lights=[];
  mesh.material=sample.mesh.material.map(source=>{
    const part=source.userData.beastLight;
    if (!part) return source;
    const material=source.clone();
    lights.push({material,source,off:part==='eye'?0:.14});
    return material;
  });
  const bind = sample.mesh.skeleton;
  mesh.bind(new T.Skeleton(bind.bones.map(joint => parts[joint.name]), bind.boneInverses), sample.mesh.bindMatrix);
  const joints = Object.values(parts);
  const rest = joints.map(joint => ({
    position: joint.position.clone(),
    orientation: joint.quaternion.clone(),
    scale: joint.scale.clone()
  }));
  sample.refs += 1;
  let disposed = false, sleeping = false;
  return {
    object, parts,
    boundsFor(name) {
      if (sample.bounds.has(name)) return sample.bounds.get(name);
      const joint = bind.bones.findIndex(bone => bone.name === name);
      if (joint < 0) return null;
      const {position, skinIndex} = mesh.geometry.attributes;
      const point = new T.Vector3(), box = new T.Box3();
      for (let index = 0; index < position.count; index += 1) {
        if (skinIndex.getX(index) !== joint) continue;
        point.fromBufferAttribute(position,index).applyMatrix4(bind.boneInverses[joint]);
        box.expandByPoint(point);
      }
      sample.bounds.set(name,box);
      return box;
    },
    setSleeping(value) {
      if (disposed || sleeping===value) return;
      sleeping=value;
      for (const {material,source,off} of lights) {
        material.color.copy(source.color).multiplyScalar(sleeping?Math.max(off,.035):1);
        material.emissiveIntensity=source.emissiveIntensity*(sleeping?off:1);
      }
    },
    reset() {
      joints.forEach((joint, index) => {
        joint.position.copy(rest[index].position);
        joint.quaternion.copy(rest[index].orientation);
        joint.scale.copy(rest[index].scale);
      });
    },
    dispose() {
      if (disposed) return;
      disposed = true;
      object.removeFromParent();
      mesh.skeleton.dispose();
      lights.forEach(({material})=>material.dispose());
      release(shape, light, sample);
    }
  };
}
