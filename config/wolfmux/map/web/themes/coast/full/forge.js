// All geometry is authored in metres in the local space of a bone or prop.
import * as T from '../../../vendor/three.module.min.js';
export { T };
export const {PI,sin,cos,pow}=Math, tau=2*PI, both=[-1,1];
// Template construction is synchronous. Store the resolution only for
// the duration of this build, including nested helpers such as rim().
let detail=1;
export function compact(create,scale=.55){
  return materials=>{
    const previous=detail;
    try{detail=scale;return create(materials);}
    finally{detail=previous;}
  };
}
const segments=(n,min=5)=>Math.max(min,Math.round(n*detail));
export const V=(...v)=>new T.Vector3(...v);
export function group(parent,x=0,y=0,z=0){
  const obj=new T.Group();
  obj.position.set(x,y,z);
  parent?.add(obj);
  return obj;
}
export function bone(parent,name,x,y,z){
  const b=new T.Bone();
  b.name=name;b.position.set(x,y,z);parent.add(b);
  return b;
}
export function mesh(parent,geo,mat,x=0,y=0,z=0){
  const obj=new T.Mesh(geo,mat);
  obj.castShadow=obj.receiveShadow=true;
  obj.position.set(x,y,z);
  parent.add(obj);
  return obj;
}
export function ball(p,m,x,y,z,a,b=a,c=a,n=16){
  n=segments(n,6);
  const o=mesh(p,new T.SphereGeometry(1,n,Math.max(detail===1?5:3,n>>1)),m,x,y,z);
  o.scale.set(a,b,c);
  return o;
}
export function block(p,m,x,y,z,w,h,d,r=0){
  const k=r?(detail===1?4:detail>=.5?3:2):1;
  const geo=new T.BoxGeometry(w,h,d,k,k,k);
  if(r){
    const {position,normal}=geo.attributes;
    const a=V(),b=V(),k=V(w/2-r,h/2-r,d/2-r);
    for(let i=0;i<position.count;i++){
      a.fromBufferAttribute(position,i);
      b.copy(a).clamp(k.clone().negate(),k);
      a.sub(b).normalize();
      normal.setXYZ(i,...a);
      b.addScaledVector(a,r);
      position.setXYZ(i,...b);
    }
  }
  return mesh(p,geo,m,x,y,z);
}
export function bar(p,m,a,b,r,q=r,n=12){
  const start=V(...a),end=V(...b),mid=start.clone().lerp(end,.5);
  const o=mesh(p,new T.CylinderGeometry(q,r,start.distanceTo(end),segments(n,4)),m,...mid);
  o.quaternion.setFromUnitVectors(V(0,1,0),end.sub(start).normalize());
  return o;
}
export function thread(p,m,points,r,n=12,sides=6){
  const curve=new T.CatmullRomCurve3(points.map(v=>V(...v)));
  return mesh(p,new T.TubeGeometry(curve,segments(n),r,segments(sides,4)),m);
}
export function plate(p,m,z,pts,depth=.02,bevel=.008){
  const shape=new T.Shape(pts.map(([x,y])=>new T.Vector2(x,y)));
  const geo=new T.ExtrudeGeometry(shape,{depth,bevelEnabled:bevel>0,bevelSize:bevel,bevelThickness:bevel,bevelSegments:detail===1?2:1});
  return mesh(p,geo,m,0,0,z);
}
export function surface(p,m,n,k,point,uv=(u,v)=>[u,v]){
  const geo=new T.BufferGeometry(),verts=[],tex=[],idx=[];
  for(let j=0;j<=k;j++)for(let i=0;i<=n;i++){
    const u=i/n,v=j/k;
    verts.push(...point(u,v));tex.push(...uv(u,v));
    if(i===n||j===k)continue;
    const a=j*(n+1)+i,b=a+n+1;
    idx.push(a,a+1,b,b,a+1,b+1);
  }
  geo.setAttribute('position',new T.Float32BufferAttribute(verts,3));
  geo.setAttribute('uv',new T.Float32BufferAttribute(tex,2));
  geo.setIndex(idx);geo.computeVertexNormals();
  return mesh(p,geo,m);
}
// Profiles are ordered from sole to crown. Each row describes height,
// half width, half depth, forward offset and an optional curved hem.
export function shell(p,m,rows,n=32,start=-PI,end=PI){
  return surface(p,m,segments(n),rows.length-1,(u,v)=>{
    const [y,x,z,d=0,hem=0]=rows[Math.round(v*(rows.length-1))],a=start+u*(end-start);
    return [x*sin(a),y+hem*cos(a),z*cos(a)+d];
  });
}
export function rim(p,m,y,w,d,r,z=0,hem=0,n=32){
  const g=group(p,0,y,z);
  return shell(g,m,[[0,w-r,d-r,0,hem],[-r,w,d,0,hem],[-r*.68,w+r,d+r,0,hem],
    [r*.68,w+r,d+r,0,hem],[r,w,d,0,hem],[0,w-r,d-r,0,hem]],n);
}
export function star(p,m,x,y,z,r,points=4){
  const pts=[];
  for(let i=0;i<points*2;i++){
    const a=i*PI/points,h=i%2?r*.338:r;
    pts.push([x+h*sin(a),y+h*cos(a)]);
  }
  return plate(p,m,z,pts,.012,.004);
}
export function blend(o,second,fraction){
  o.userData.joint=second;
  o.userData.fraction=fraction;
  return o;
}

// Weld by material. Plates ride a single bone, soft fabric and plumes have
// interpolated weights. All parts share one skeleton and bind transform.
export function weld(root,skinned=true){
  root.updateMatrixWorld(true);
  const sets=new Map(),bones=[];
  root.traverse(o=>{
    if(o.isBone)bones.push(o);
    if(!o.isMesh)return;
    if(!sets.has(o.material))sets.set(o.material,[]);
    sets.get(o.material).push(o);
  });
  const basis=root.matrixWorld.clone().invert(),mat=[],pos=[],normal=[],tex=[],ids=[],weights=[],indices=[];
  const g=new T.BufferGeometry(),v=V(),matrix=new T.Matrix4(),nm=new T.Matrix3();
  for(const [m,objects] of sets){
    const start=indices.length;
    for(const o of objects){
      const geo=o.geometry,attr=geo.attributes,offset=pos.length/3;
      matrix.multiplyMatrices(basis,o.matrixWorld);
      nm.getNormalMatrix(matrix);
      let joint=o.parent;
      while(joint&&!joint.isBone)joint=joint.parent;
      const a=bones.indexOf(joint),b=o.userData.joint?bones.indexOf(o.userData.joint):a;
      if(skinned&&(a<0||b<0))throw Error('Missing bone for '+o.name);
      for(let i=0;i<attr.position.count;i++){
        v.fromBufferAttribute(attr.position,i);
        if(skinned){
          const f=o.userData.fraction?.(v,attr.uv.getY(i))??0;
          ids.push(a,b,0,0);weights.push(1-f,f,0,0);
        }
        pos.push(...v.applyMatrix4(matrix));
        normal.push(...v.fromBufferAttribute(attr.normal,i).applyNormalMatrix(nm));
        tex.push(attr.uv.getX(i),attr.uv.getY(i));
      }
      if(geo.index)for(const i of geo.index.array)indices.push(offset+i);
      else for(let i=0;i<attr.position.count;i++)indices.push(offset+i);
      o.removeFromParent();geo.dispose();
    }
    g.addGroup(start,indices.length-start,mat.length);
    mat.push(m);
  }
  for(const [name,data,k] of [['position',pos,3],['normal',normal,3],['uv',tex,2]])
    g.setAttribute(name,new T.Float32BufferAttribute(data,k));
  g.setIndex(indices);
  let object;
  if(skinned){
    g.setAttribute('skinIndex',new T.Uint16BufferAttribute(ids,4));
    g.setAttribute('skinWeight',new T.Float32BufferAttribute(weights,4));
    object=new T.SkinnedMesh(g,mat);
    object.bind(new T.Skeleton(bones));
    object.frustumCulled=false;
  }else object=new T.Mesh(g,mat);
  object.castShadow=object.receiveShadow=true;
  root.add(object);
  return object;
}

// Tapered swept sections for tails, plumage and clothing folds.
export function tuft(p,m,rows,n=12,k=9){
  n=segments(n);k=segments(k);
  const path=new T.CatmullRomCurve3(rows.map(([x,y,z])=>V(x,y,z)));
  const frames=path.computeFrenetFrames(n,false);
  return surface(p,m,k,n,(u,v)=>{
    const i=Math.round(v*n),step=v*(rows.length-1),j=Math.min(rows.length-2,Math.floor(step));
    const radius=rows[j][3]+(rows[j+1][3]-rows[j][3])*(step-j);
    return path.getPointAt(v).addScaledVector(frames.normals[i],cos(u*tau)*radius)
      .addScaledVector(frames.binormals[i],sin(u*tau)*radius).toArray();
  });
}
export function dye(base,color){
  const mat=base.clone();mat.color.setHex(color);return mat;
}
