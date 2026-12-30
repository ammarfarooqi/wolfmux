import * as T from '../../vendor/three.module.min.js';

export const TAU = 2 * Math.PI;
export function hash(str) {
  let h = 2166136261;
  for (const c of str) h = Math.imul(h ^ c.codePointAt(0), 16777619);
  return h >>> 0;
}
export function random(seed) {
  let n = hash(seed);
  return () => ((n = Math.imul(n, 1664525) + 1013904223 >>> 0) / 4294967296);
}

const geometry = new Map();
function shape(key, build) {
  if (!geometry.has(key)) geometry.set(key, build());
  return geometry.get(key);
}
export function group(parent, x = 0, y = 0, z = 0, turn = 0) {
  const g = new T.Group();
  g.position.set(x, y, z);
  g.rotation.y = turn;
  parent?.add(g);
  return g;
}
export function form(parent, geo, color, x, y, z, w = 1, h = 1, d = 1) {
  const g = group(parent, x, y, z);
  g.scale.set(w, h, d);
  g.userData.shape = geo;
  g.userData.tint = color;
  return g;
}
export function ball(p, c, x, y, z, w, h = w, d = w, n = 10) {
  return form(p, shape('s'+n, () => new T.SphereGeometry(1, n, Math.ceil(n*.65))), c, x,y,z,w,h,d);
}
export function box(p,c,x,y,z,w,h,d,r=0) {
  if (!r) return form(p, shape('b', () => new T.BoxGeometry()), c,x,y,z,w,h,d);
  // Round the eight corners of a cuboid without beveling the broad faces.
  const geo = shape([w,h,d,r].join(','), () => {
    const b = new T.BoxGeometry(w,h,d,4,4,4);
    const v = b.attributes.position, a = new T.Vector3(), off = new T.Vector3();
    const half = new T.Vector3(w/2-r,h/2-r,d/2-r);
    for (let i=0; i<v.count; i++) {
      a.fromBufferAttribute(v,i);
      off.set(Math.sign(a.x)*half.x,Math.sign(a.y)*half.y,Math.sign(a.z)*half.z);
      a.set(Math.abs(a.x)<w*.49?0:a.x, Math.abs(a.y)<h*.49?0:a.y, Math.abs(a.z)<d*.49?0:a.z)
        .normalize().multiplyScalar(r).add(off);
      v.setXYZ(i,a.x,a.y,a.z);
    }
    b.computeVertexNormals();
    return b;
  });
  return form(p,geo,c,x,y,z);
}
export function drum(p,c,x,y,z,r,h,top=r,n=16) {
  const ratio = top/r;
  return form(p,shape('d'+n+'-'+ratio,()=>new T.CylinderGeometry(ratio,1,1,n)),c,x,y,z,r,h,r);
}
export function stick(p,c,a,b,r,top=r,n=8) {
  const start = new T.Vector3(...a), end = new T.Vector3(...b);
  const m = start.clone().lerp(end,.5);
  const piece = drum(p,c,m.x,m.y,m.z,r,start.distanceTo(end),top,n);
  piece.quaternion.setFromUnitVectors(new T.Vector3(0,1,0),end.sub(start).normalize());
  return piece;
}
export function hoop(p,c,x,y,z,r,t,n=20) {
  return form(p,shape('o'+n+'-'+t/r,()=>new T.TorusGeometry(1,t/r,6,n)),c,x,y,z,r,r,r);
}
export function rock(p,c,x,y,z,w,h,d) {
  return form(p,shape('i',()=>new T.IcosahedronGeometry(1,0)),c,x,y,z,w,h,d);
}
// Bake modeling hierarchies directly into indexed, vertex-coloured buffers.
// Only animated joints survive. Cached primitives never enter the scene.
export function bake(root, material, joints = []) {
  root.updateWorldMatrix(true,true);
  const inverse = root.matrixWorld.clone().invert();
  let nv = 0, ni = 0;
  root.traverse(({userData:{shape:s}}) => {
    if (s) { nv+=s.attributes.position.count; ni+=s.index?.count ?? s.attributes.position.count; }
  });
  const a = new Float32Array(nv*3), b = new Float32Array(nv*3), c = new Float32Array(nv*3);
  const indices = nv>65535 ? new Uint32Array(ni) : new Uint16Array(ni);
  const v = new T.Vector3(), rgb = new T.Vector3(), tint = new T.Color(), m = new T.Matrix4(), n = new T.Matrix3();
  // Each moving part has one rigid transform. One palette per shared
  // worktable keeps the complete crew and furniture in a single draw.
  const rig=joints.length ? [root,...joints] : null;
  const bones=rig && new Uint16Array(nv*4);
  const weights=rig && new Uint8Array(nv*4);
  if(rig)rig.forEach((joint,index)=>{joint.userData.rigid=index;});
  let i=0,j=0;
  root.traverse(o => {
    const s = o.userData.shape;
    if (!s) return;
    let part=o;
    if(rig)while(part.userData.rigid===undefined)part=part.parent;
    m.multiplyMatrices(inverse,o.matrixWorld);
    n.getNormalMatrix(m);
    tint.set(o.userData.tint);
    const {position,normal,color} = s.attributes;
    if(color)rgb.set(tint.r,tint.g,tint.b);
    if (s.index) for (const idx of s.index.array) indices[j++]=idx+i;
    else for (let k=0;k<position.count;k++) indices[j++]=k+i;
    for (let k=0;k<position.count;k++,i++) {
      if(rig){bones[4*i]=part.userData.rigid;weights[4*i]=255;}
      v.fromBufferAttribute(position,k).applyMatrix4(m).toArray(a,i*3);
      v.fromBufferAttribute(normal,k).applyNormalMatrix(n).toArray(b,i*3);
      if(color) v.fromBufferAttribute(color,k).multiply(rgb).toArray(c,i*3);
      else tint.toArray(c,i*3);
    }
  });
  const g = new T.BufferGeometry();
  for (const [key,array] of [['position',a],['normal',b],['color',c]])
    g.setAttribute(key,new T.BufferAttribute(array,3));
  g.setIndex(new T.BufferAttribute(indices,1));
  let mesh;
  if(rig) {
    const keep=new Set();
    for(let bone of rig)while(bone && !keep.has(bone)) {
      keep.add(bone);
      if(bone===root)break;
      bone=bone.parent;
    }
    for(const parent of keep) {
      for(let i=parent.children.length-1;i>=0;i--) {
        const child=parent.children[i];
        if(!keep.has(child))parent.remove(child);
      }
    }
    g.setAttribute('skinIndex',new T.BufferAttribute(bones,4));
    g.setAttribute('skinWeight',new T.BufferAttribute(weights,4,true));
    mesh=new T.SkinnedMesh(g,material);
    mesh.bind(new T.Skeleton(rig),root.matrixWorld);
    // A shadow pass can leave Three's skeleton cache one frame ahead.
    // If the next colour pass still has the last pose, upload this one.
    let renderedVersion;
    mesh.onBeforeRender=()=>{
      const {skeleton}=mesh;
      if(skeleton.boneTexture && skeleton.boneTexture.version===renderedVersion)skeleton.update();
    };
    mesh.onAfterRender=()=>{renderedVersion=mesh.skeleton.boneTexture?.version;};
    // Avoid CPU skinning of every vertex to compute culling bounds.
    g.computeBoundingSphere();
    mesh.boundingSphere=g.boundingSphere.clone();
    mesh.boundingSphere.radius+=2;
  } else {
    root.clear();
    mesh=new T.Mesh(g,material);
  }
  mesh.castShadow = mesh.receiveShadow = true;
  root.add(mesh);
  return mesh;
}
