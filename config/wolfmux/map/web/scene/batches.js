import { Group, InstancedMesh, Matrix4 } from '../vendor/three.module.min.js';

// Cache each look during a rebuild and batch identical parts across rooms.
export function createBatches({ disposeSources = true } = {}) {
  const templates = new Map();
  const geometries = new Map();
  const translation = new Matrix4();
  const group = new Group();

  function add(make, options, x, y, z, scale = 1) {
    const key = JSON.stringify(options);
    if (!templates.has(make)) templates.set(make, new Map());
    const variants = templates.get(make);
    if (!variants.has(key)) {
      const template = make(options);
      template.updateMatrixWorld(true);
      variants.set(key, template);
    }
    translation.makeScale(scale, scale, scale).setPosition(x, y, z);
    variants.get(key).traverse((part) => {
      if (!part.isMesh) return;
      if (!geometries.has(part.geometry)) geometries.set(part.geometry, new Map());
      const materials = geometries.get(part.geometry);
      if (!materials.has(part.material)) materials.set(part.material, []);
      materials.get(part.material).push(new Matrix4().multiplyMatrices(translation, part.matrixWorld));
    });
  }

  function build() {
    for (const [geometry, materials] of geometries) {
      for (const [material, matrices] of materials) {
        const mesh = new InstancedMesh(geometry, material, matrices.length);
        matrices.forEach((matrix, index) => mesh.setMatrixAt(index, matrix));
        mesh.instanceMatrix.needsUpdate = true;
        group.add(mesh);
      }
    }
    return group;
  }

  function dispose() {
    const materials = new Set();
    group.children.forEach((mesh) => mesh.dispose());
    for (const [geometry, byMaterial] of disposeSources ? geometries : []) {
      geometry.dispose();
      for (const material of byMaterial.keys()) {
        for (const entry of Array.isArray(material) ? material : [material]) materials.add(entry);
      }
    }
    materials.forEach((material) => { if (!material.userData.shared) material.dispose(); });
    group.removeFromParent();
  }

  return { add, build, dispose };
}

export function disposeObject(object) {
  object.traverse((part) => {
    if (!part.isMesh && !part.isLine) return;
    if (part.isInstancedMesh) part.dispose();
    if (!part.geometry.userData.shared) part.geometry.dispose();
    (Array.isArray(part.material) ? part.material : [part.material])
      .forEach((material) => { if (!material.userData.shared) material.dispose(); });
  });
  object.removeFromParent();
}
