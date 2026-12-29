import * as T from '../../vendor/three.module.min.js';
import { ball, box, drum, form, group, hoop, random, rock, stick, TAU } from './forms.js';

export function ocean() {
  const mat=new T.ShaderMaterial({
    uniforms:{time:{value:0}},
    vertexShader:`
      varying vec2 point;
      void main(){
        point=(modelMatrix*vec4(position,1.)).xz;
        gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);
      }`,
    fragmentShader:`
      varying vec2 point;
      uniform float time;
      float hash(vec2 p) {
        vec3 a=fract(vec3(p.xyx)*vec3(.1031,.103,.0973));
        a+=dot(a,a.yzx+33.33);
        return fract((a.x+a.y)*a.z);
      }
      float noise(vec2 p){
        vec2 f=fract(p),i=floor(p); f=f*f*(3.-2.*f);
        return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),mix(hash(i+vec2(0,1)),hash(i+1.),f.x),f.y);
      }
      void main(){
        vec2 p=point; float t=time*.28;
        float swell=noise(p*.13+vec2(t*.08,0));
        float n=noise(p*vec2(.5,1.25)+swell+vec2(0.,t*.36));
        float v=noise(p*vec2(1.25,4.45)+vec2(t,n));
        float deep=clamp(.36+sin(p.y*.049)*.17+sin(p.x*.067)*.09+swell*.37+n*.099,0.,1.);
        vec3 col=mix(vec3(.008,.48,.61),vec3(.009,.093,.27),deep);
        col+=vec3(.00,.042,.045)*smoothstep(.48,.58,n);
        col+=vec3(.08,.18,.17)*smoothstep(.765,.796,v*.67+n*.33);
        col+=vec3(.64,.85,.83)*smoothstep(.877,.9,v*.82+n*.18);
        gl_FragColor=vec4(col,1.);
        #include <colorspace_fragment>
      }`
  });
  const m=new T.Mesh(new T.PlaneGeometry(1000,1000),mat);
  m.rotation.x=-Math.PI/2;
  m.position.y=-1.62;
  return m;
}

const ivory=0xfff0cc, ink=0x233856, wood=0x83482e, gold=0xffb323;
function terrain(p,rx,rz,seed,rand) {
  const count=54, phase=rand()*TAU, a=[];
  for(let i=0;i<count;i++) {
    const t=TAU*i/count;
    const r=1+.044*Math.sin(3*t+phase)+.034*Math.sin(5*t-phase)+.022*Math.cos(8*t+phase)+rand()*.018;
    a.push([Math.sin(t)*r,Math.cos(t)*r]);
  }
  const verts=[], colors=[];
  function point(i,r,y){
    const q=a[i%count];
    return [q[0]*rx*r,y,q[1]*rz*r];
  }
  function band(r,y,s,h,c,variance=.06) {
    for(let i=0;i<count;i++) {
      const tint=new T.Color(c).multiplyScalar(1-variance*rand());
      const u=point(i,r,y), v=point(i+1,r,y), w=point(i,s,h), k=point(i+1,s,h);
      verts.push(...u,...w,...v,...v,...w,...k);
      for(let j=0;j<6;j++) colors.push(...tint.toArray());
    }
  }
  band(0,0,.865,0,0xa6cf58,.014);
  band(.865,0,.921,-.064,0x9ccc4c);
  band(.921,-.064,.959,-.245,0x65a941);
  band(.959,-.245,.942,-.381,0x408645);
  band(.942,-.381,.948,-.77,0xbc7548,.21);
  band(.948,-.77,.977,-1.092,0xe3a569,.2);
  band(.977,-1.092,1.012,-1.143,0xffda88);
  band(1.012,-1.143,1.076,-1.466,0xffdc94);
  band(1.076,-1.466,1.088,-1.52,0xfff2cb);
  band(1.088,-1.52,1.101,-1.536,0xb7ffeb);
  band(1.101,-1.536,1.124,-1.551,0x52dccb);
  const g=new T.BufferGeometry();
  g.setAttribute('position',new T.Float32BufferAttribute(verts,3));
  g.setAttribute('color',new T.Float32BufferAttribute(colors,3));
  g.computeVertexNormals();
  form(p,g,0xffffff,0,0,0);
  // A translucent shelf fades the shallows smoothly into the surrounding ocean.
  const shelf=new T.RingGeometry(1,1.36,count,1);
  const pos=shelf.attributes.position, col=[];
  for(let i=0;i<pos.count;i++){
    const q=a[(i%(count+1))%count];
    const r=i<=count?1.059:1.33;
    pos.setXYZ(i,q[0]*rx*r,0,q[1]*rz*r);
    col.push(.024,.79,.759,i<=count?.93:0);
  }
  shelf.setAttribute('color',new T.Float32BufferAttribute(col,4));
  return shelf;
}
function pine(p,x,y,z,size,rand) {
  const stem=group(p,x,y,z,rand()*TAU);
  stem.scale.setScalar(size);
  stick(stem,wood,[0,0,0],[.214,1.79,0],.147,.099);
  stick(stem,wood,[.108,.77,0],[-.63,1.265,0],.1,.061);
  for(const [i,j,r] of [[-.513,1.45,.677],[.468,1.832,.774],[-.1,2.318,.732]]) {
    ball(stem,0x166149,i,j,0,r,r*.65,r,9);
    ball(stem,0x239e59,i-.058,j+.149,-.033,r*.949,r*.648,r*.939,9);
    ball(stem,0x74bd41,i-.198,j+r*.456,.037,r*.687,r*.368,r*.74,8);
  }
}
function brush(p,x,y,z,r,rand,flower=false) {
  const g=group(p,x,y,z,rand()*TAU);
  g.scale.setScalar(r);
  for(let k=0;k<7;k++) {
    const a=k*TAU/7;
    const s=group(g,0,0,0,a);
    const leaf=ball(s,k%2?0x268745:0x4ba53c,0,.296,.25,.166,.473+rand()*.198,.148,6);
    leaf.rotation.x=.434+rand()*.718;
    if(flower && k%2) ball(s,k===3?ivory:0xff8743,0,.741,.27,.163,.139,.157,7);
  }
}
export function island(p,rx,rz,seed,color,kind,human) {
  const rand=random(seed);
  const shelf=terrain(p,rx,rz,seed,rand);
  const side=kind%2?-1:1;
  for(let cluster=0;cluster<5;cluster++) {
    const angle=[-1.28,1.34,-2.229,2.249,3.17][cluster]+rand()*.23;
    const x=Math.sin(angle)*rx*.835, z=Math.cos(angle)*rz*.829;
    const nearTower=Math.sign(x)===side && z<0;
    const s=nearTower?.369:Math.min(1.275,rx*.152);
    if(cluster>=2 && !nearTower) pine(p,x,0,z,s*(1.22+rand()*.45),rand);
    for(let j=0;j<4;j++){
      const r=(.36+rand()*.645)*s;
      const dx=x+(rand()-.5)*1.941, dz=z+(rand()-.5)*1.288;
      if(j%2) brush(p,dx,0,dz,r,rand,true);
      else ball(p,j===2?0x529c37:0x1f8142,dx,0,dz,r,r*.88,r,8);
    }
  }
  for(let i=0;i<rx*4;i++) {
    const a=rand()*TAU,r=.743+rand()*.171,x=Math.sin(a)*rx*r,z=Math.cos(a)*rz*r;
    const v=rand();
    if(v<.2) brush(p,x,0,z,.317+rand()*.342,rand);
    else for(let k=0;k<3;k++) {
      const g=rock(p,v>.66?0xffe775:0x78ae3b,x+rand()*.35,.048,z+rand()*.36,.047,.112,.051);
      g.rotation.z=rand()-.5;
    }
  }
  for(let i=0;i<3;i++) {
    const a=rand()*TAU;
    for(let k=0;k<4;k++) {
      const t=a+.063*k,r=1.043+rand()*.07,w=.274+rand()*.56;
      rock(p,k%2?0x796f73:0x9c8c7d,Math.sin(t)*rx*r,-1.325,Math.cos(t)*rz*r,w,w*(.67+rand()),w*.853);
    }
  }
  const bx=side*rx*.536, bz=-rz*.496;
  landmark(group(p,bx,0,bz,-side*.32),color,kind,human);
  if(human) pier(group(p,-side*rx*.675,0,rz*.484,-side*.839));
  return shelf;
}
function pier(p) {
  for(let k=0;k<10;k++) {
    box(p,k%2?0xd69252:0xeaa564,0,-.086,k*.411,1.718,.161,.39);
    if(k%4===0)for(const s of [-1,1]) {
      drum(p,wood,s*.832,-.785,k*.411,.118,2.126);
      drum(p,ivory,s*.832,.094,k*.411,.127,.147);
    }
  }
}
function landmark(p,color,kind,hub) {
  const h=hub?4.44:2.577;
  drum(p,ink,0,.204,0,1.172,.41,1.111,12);
  drum(p,ivory,0,h/2+.21,0,1.081,h,.724,16);
  drum(p,color,0,h*.741,0,.917,.619,.848,16);
  drum(p,ink,0,h+.229,0,.986,.184,1.055,16);
  drum(p,wood,0,h+.389,0,1.065,.174,.998,16);
  box(p,wood,0,.566,.989,.635,1.098,.138,.066);
  ball(p,gold,.198,.562,1.085,.076);
  box(p,color,0,1.214,1.01,.958,.132,.557).rotation.x=.21;
  for(let k=0;k<4;k++) {
    const g=group(p,0,0,0,k*TAU/4);
    ball(g,ink,0,h*.75,.864,.201,.232,.075);
    ball(g,0x6cddef,0,h*.75,.913,.142,.151,.064);
    stick(g,ink,[0,h+.386,.651],[0,h+1.343,.651],.057);
  }
  drum(p,hub?0xffdd64:0x8de0ec,0,h+.891,0,.619,.86,.619,12);
  drum(p,ink,0,h+1.326,0,.887,.129,.887,16);
  drum(p,color,0,h+1.681,0,.955,.648,.165,16);
  drum(p,gold,0,h+2.081,0,.13,.201);
  stick(p,wood,[0,h+2,0],[0,h+3.214,0],.046);
  box(p,color,.594,h+2.84,0,1.18,.641,.049);
  box(p,ivory,.468,h+2.84,.031,.265,.265,.021).rotation.z=.785;
  if(!hub && kind%3===1) {
    const fan=group(p,0,h+.84,1.075);
    for(let k=0;k<4;k++) {
      const g=group(fan);g.rotation.z=k*TAU/4+.516;
      box(g,wood,0,.814,0,.072,1.663,.068);
      box(g,ivory,.147,1.121,0,.264,1.087,.05);
    }
    ball(fan,gold,0,0,.042,.189);
  }
}
