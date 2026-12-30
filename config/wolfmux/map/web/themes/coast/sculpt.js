// Reusable hard panels and soft, tapered curves for the island inhabitants.
import * as T from '../../vendor/three.module.min.js';
import { ball, form, group, stick, TAU } from './forms.js';

export const ink=0x141b39, navy=0x233762, milk=0xfff1cc, gold=0xffb525, ice=0x66fffe,
  steel=0x82a9c5, white=0xffffff, red=0xed3a38, brass=0xb45e1d;
export const sides=[-1,1];
const shapes=new Map();
function cached(key,make){
  if(!shapes.has(key))shapes.set(key,make());
  return shapes.get(key);
}

export function plate(p,c,z,points,depth=.054,bevel=.014) {
  const g=cached('plate:'+points+':'+depth+':'+bevel,()=>{
    const path=new T.Shape(points.map(([x,y])=>new T.Vector2(x,y)));
    return new T.ExtrudeGeometry(path,{depth,bevelEnabled:bevel>0,bevelSize:bevel,bevelThickness:bevel,bevelSegments:1});
  });
  return form(p,g,c,0,0,z);
}

// Control points contain the centre of the section and its radius.
export function sweep(p,c,points,steps=12,sides=8) {
  const g=cached('arc:'+points+':'+steps+':'+sides,()=>{
    const curve=new T.CatmullRomCurve3(points.map(([x,y,z])=>new T.Vector3(x,y,z)));
    const frames=curve.computeFrenetFrames(steps,false),v=[],indices=[];
    for(let i=0;i<=steps;i++){
      const t=i/steps, a=t*(points.length-1), k=Math.min(points.length-2,Math.floor(a));
      const r=points[k][3]+(a-k)*(points[k+1][3]-points[k][3]);
      const center=curve.getPoint(t);
      for(let j=0;j<sides;j++){
        const theta=TAU*j/sides;
        const pos=center.clone().addScaledVector(frames.normals[i],Math.cos(theta)*r)
          .addScaledVector(frames.binormals[i],Math.sin(theta)*r);
        v.push(pos.x,pos.y,pos.z);
        const m=i*sides+j,n=i*sides+(j+1)%sides;
        if(i)indices.push(m-sides,n-sides,m,m,n-sides,n);
      }
    }
    for(let j=2;j<sides;j++){
      const last=steps*sides;
      indices.push(0,j,j-1,last,last+j-1,last+j);
    }
    const geo=new T.BufferGeometry();
    geo.setAttribute('position',new T.Float32BufferAttribute(v,3));
    geo.setIndex(indices);geo.computeVertexNormals();
    return geo;
  });
  return form(p,g,c,0,0,0);
}

export function eye(p,x,y,z,r,c=ink) {
  ball(p,c,x,y,z,r,r*1.12,r*.62);
  ball(p,white,x-r*.29,y+r*.37,z+r*.53,r*.278);
}

export function lens(p,x,y,z,r,tint=ice){
  const g=group(p,x,y,z);
  for(const [color,depth,radius] of [[ink,0,1],[steel,.045,.85],[navy,.07,.73],[tint,.092,.53],[ink,.108,.29]])
    stick(g,color,[0,0,depth-.068],[0,0,depth],r*radius,r*radius,16);
  ball(g,white,-r*.236,r*.243,.113,r*.121);
  return g;
}
