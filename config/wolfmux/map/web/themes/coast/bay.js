import * as T from '../../vendor/three.module.min.js';
import { bake, ball, box, drum, form, group, hoop, random, rock, stick, TAU } from './forms.js';

export function ocean(color) {
  const tint=new T.Color(color??0x000000);
  const mat=new T.ShaderMaterial({
    uniforms:{time:{value:0},tint:{value:tint},tinted:{value:color?.8:0}},
    vertexShader:`
      varying vec2 point;
      void main(){
        point=(modelMatrix*vec4(position,1.)).xz;
        gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);
      }`,
    fragmentShader:`
      varying vec2 point;
      uniform float time;
      uniform vec3 tint;
      uniform float tinted;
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
        vec3 col=mix(vec3(.01,.488,.634),vec3(.003,.063,.248),deep);
        col+=vec3(.00,.023,.024)*smoothstep(.48,.58,n);
        col+=vec3(.08,.18,.17)*smoothstep(.79,.82,v*.67+n*.33);
        col+=vec3(.64,.85,.83)*smoothstep(.912,.942,v*.82+n*.18);
        gl_FragColor=vec4(mix(col,tint,tinted),1.);
        #include <colorspace_fragment>
      }`
  });
  const m=new T.Mesh(new T.PlaneGeometry(1000,1000),mat);
  m.rotation.x=-Math.PI/2;
  m.position.y=-1.62;
  return m;
}

const ivory=0xfff0cc, ink=0x233856, wood=0x83482e, gold=0xffb323;
function terrain(p,rx,rz,seed,rand,pods,kind) {
  const count=76, phase=rand()*TAU, a=[];
  for(let i=0;i<count;i++) {
    const t=TAU*i/count;
    const r=1+.052*Math.sin(3*t+phase)+.036*Math.sin(5*t-phase)+.028*Math.cos(8*t+phase)+rand()*.019;
    a.push([Math.sin(t)*r,Math.cos(t)*r]);
  }
  const verts=[], colors=[];
  function point(i,r,y){
    const q=a[i%count];
    const t=TAU*i/count;
    const shelf=Math.max(0,r-.928)*(.67*Math.sin(t*3+phase)+.34*Math.sin(5*t));
    return [q[0]*rx*(r+shelf),y,q[1]*rz*(r+shelf)];
  }
  function band(r,y,s,h,c,variance=.06) {
    for(let i=0;i<count;i++) {
      const tint=new T.Color(c).multiplyScalar(1-variance*rand());
      const u=point(i,r,y), v=point(i+1,r,y), w=point(i,s,h), k=point(i+1,s,h);
      verts.push(...u,...w,...v,...v,...w,...k);
      for(let j=0;j<6;j++) colors.push(...tint.toArray());
    }
  }
  const turf = new T.Color([0x89c74e,0x90c853,0xa1d457,0x70c669,0xb1c954,0x6bc878,0xc2ca59][kind%7]);
  const path = new T.Color(0xffcc76);
  const green = new T.Color(0x4aa640);
  function meadow([x,y,z]) {
    const v = Math.sin(x*3+Math.cos(z*4)) * Math.cos(z*3) + Math.sin(x+phase)*Math.sin(z*1.7);
    const dist = Math.min(...pods.map(([a,b])=>Math.hypot(x-a,z-b)));
    const t = Math.min(1,Math.max(0, (dist-1.744+.149*v)*.91));
    const shade = .78+.227*Math.min(1,Math.max(0,(dist-1.13)*.6));
    const edge = Math.hypot(x/rx,z/rz);
    return path.clone().lerp(turf,t).lerp(green,Math.max(0,edge-.606)*.957)
      .multiplyScalar(shade*(.973+v*.054)).toArray();
  }
  let prev=a.map(()=>[0,0,0]);
  for(let j=1;j<=37;j++) {
    const next=a.map((_,i)=>point(i,.865*j/37,0));
    const inner=prev.map(meadow),outer=next.map(meadow);
    for (let i=0;i<count;i++) {
      const k=(i+1)%count;
      verts.push(...prev[i],...next[i],...prev[k],...prev[k],...next[i],...next[k]);
      colors.push(...inner[i],...outer[i],...inner[k],...inner[k],...outer[i],...outer[k]);
    }
    prev=next;
  }
  band(.865,0,.921,-.064,0x7ebc41);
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
    const r=i<=count?1.0:1.423;
    pos.setXYZ(i,q[0]*rx*r,0,q[1]*rz*r);
    col.push(.024,.79,.759,i<=count?.93:0);
  }
  shelf.setAttribute('color',new T.Float32BufferAttribute(col,4));
  return shelf;
}
function pine(p,x,y,z,size,rand,stems) {
  const stem=group(p,x,y,z,rand()*TAU);
  stem.scale.setScalar(size);
  stems.push(stem);
  stick(stem,wood,[0,0,0],[.214,1.79,0],.147,.099);
  stick(stem,wood,[.108,.77,0],[-.63,1.265,0],.1,.061);
  for(const [i,j,r] of [[-.513,1.45,.677],[.468,1.832,.774],[-.1,2.318,.732]]) {
    ball(stem,0x105443,i,j,0,r,r*.777,r,10);
    for (let k=0;k<5;k++) {
      const t=k*TAU/5, dx=Math.cos(t), dz=Math.sin(t);
      ball(stem,k%2?0x1e9052:0x2f9c46,i+dx*r*.61,j+.216,dz*r*.61,r*.549,r*.548,r*.55,8);
      ball(stem,k%2?0x6cb438:0x96bc32,i+dx*r*.473,j+.41,dz*r*.493,r*.512,r*.432,r*.511,8);
    }
    ball(stem,0x74bd41,i-.098,j+.531,.037,r*.687,r*.368,r*.74,10);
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
export function island(p,rx,rz,seed,kind,human,pods,trees,stems,light=false) {
  const rand=random(seed);
  const shelf=terrain(p,rx,rz,seed,rand,pods,kind);
  const side=kind%2?-1:1;
  for(let cluster=0;cluster<(light?3:5);cluster++) {
    const angle=[-1.28,1.34,-2.229,2.249,3.17][cluster]+rand()*.23;
    const x=Math.sin(angle)*rx*.835, z=Math.cos(angle)*rz*.829;
    const nearTower=Math.sign(x)===side && z<0;
    const s=nearTower?.369:Math.min(1.275,rx*.152);
    if(!light && cluster>=2 && !nearTower) {
      pine(trees,x,0,z,s*(.988+rand()*.416),rand,stems);
      pine(trees,x+1.06*s,0,z-.334,s*.724,rand,stems);
    }
    for(let j=0;j<4;j++){
      const r=(.36+rand()*.645)*s;
      const dx=x+(rand()-.5)*1.941, dz=z+(rand()-.5)*1.288;
      if(j%2) brush(p,dx,0,dz,r,rand,true);
      else ball(p,j===2?0x529c37:0x1f8142,dx,0,dz,r,r*.88,r,8);
    }
  }
  for(let i=0;i<rx*(light?1.5:8);i++) {
    const a=rand()*TAU,r=.721+rand()*.101,x=Math.sin(a)*rx*r,z=Math.cos(a)*rz*r;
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
export function landmark(trees,rx,rz,color,kind,hub,urgent,busy,wind) {
  const side=kind%2?-1:1;
  const bx=side*rx*(rx>9?.32:.519), bz=-rz*(rx>9?.767:.558);
  const p=group(trees,bx,0,bz,-side*.32);
  const h=hub?4.44:[2.7,2.92,2.1,1.95,2.7,1.77,2.01][kind%7];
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
  if(!hub && kind%3===2) {
    ball(p,color,0,h+.495,0,1.16,1.207,1.16,18);
    drum(p,ivory,0,h+.49,0,1.211,.167,1.211,20);
    const lens=group(p,0,h+1.017,.146,-.57);
    lens.rotation.x=-.425;
    stick(lens,ink,[0,0,0],[0,0,1.677],.318,.463,16);
    stick(lens,gold,[0,0,1.572],[0,0,1.746],.482,.482,16);
    ball(lens,0x4ae1e6,0,0,1.763,.418,.418,.134);
  } else if (!hub && kind%3===0) {
    for(let j=0;j<3;j++) {
      drum(p,color,0,h+.619+j*.503,0,1.374-j*.31,.594,.776-j*.31,8);
      drum(p,ivory,0,h+.351+j*.503,0,1.388-j*.31,.092,1.346-j*.31,8);
    }
  } else {
  drum(p,hub?0xffdd64:0x8de0ec,0,h+.891,0,.619,.86,.619,12);
  drum(p,ink,0,h+1.326,0,.887,.129,.887,16);
  drum(p,color,0,h+1.681,0,.955,.648,.165,16);
  }
  drum(p,gold,0,h+2.081,0,.13,.201);
  stick(p,wood,[0,h+2,0],[0,h+3.214,0],.046);
  if(!hub && kind%3===1) {
    const fan=group(p,0,h+.84,1.075);
    for(let k=0;k<4;k++) {
      const g=group(fan);g.rotation.z=k*TAU/4+.516;
      box(g,wood,0,.814,0,.072,1.663,.068);
      box(g,ivory,.147,1.121,0,.264,1.087,.05);
    }
    wind.fan=fan;
    ball(fan,gold,0,0,.042,.189);
  }
  else if(!hub && kind%3===0) {
    const chimney=group(p,.881,h+1.1,-.173);
    drum(chimney,wood,0,0,0,.194,.96);
    drum(chimney,ink,0,.507,0,.244,.158);
    for(let i=0;i<4;i++) {
      const puff=group(chimney,0,.59,0);
      ball(puff,0xe3ebdb,0,0,0,.269,.217,.236,8);
      ball(puff,ivory,.159,.047,0,.181,.163,.164,8);
      wind.smoke.push(puff);
    }
  }
  if(urgent) {
    const warning=group(p,0,h+3.109,0,.32);
    warning.rotation.x=-.566;
    ball(warning,0x752521,0,0,0,1.047,1.047,.149);
    ball(warning,0xff652c,0,0,.096,.932,.932,.142);
    box(warning,ivory,0,.196,.236,.264,.776,.076);
    ball(warning,ivory,0,-.472,.222,.157,.157,.079);
    return warning.getWorldPosition(new T.Vector3());
  }
  if(busy) {
    for(const s of [-1,1])for(let i=0;i<2;i++)
      stick(p,gold,[s*1.18,h+.89+i*.49,0],[s*(1.938-i*.15),h+.87+i*.849,0],.083);
    ball(p,gold,0,h+3.222,0,.16);
  }
  // The cloth is hinged along the mast and between strips.
  for(let i=0;i<5;i++) {
    const strip=i?group(wind.flag[i-1],.28):group(p,0,h+2.84);
    wind.flag.push(strip);
    box(strip,color,.14,0,0,.294,.641,.049);
    if(i===1)box(strip,ivory,.14,0,.031,.181,.181,.021).rotation.z=.785;
  }
}

// Keep the same gust passing through the canopy, flag and sails even when
// a change of lighting replaces the tower.
export function breeze(id) {
  const phase=random(id)()*TAU;
  const stems=[];
  let wind;
  return {
    stems,
    resetTower(){return wind={flag:[],smoke:[],fan:null};},
    towerJoints(){return wind.flag.concat(wind.smoke,wind.fan||[]);},
    update(t){
      const gust=Math.sin(t*1.48+phase);
      for(const stem of stems) {
        const swaying=Math.sin(t*2.27+phase+stem.position.x*.36);
        stem.rotation.z=-.035*gust-.028*swaying;
        stem.rotation.x=.019*swaying;
      }
      if(wind.fan)wind.fan.rotation.z=phase-t*(.74+phase*.032)-gust*.078;
      let previous=0;
      for(let i=0;i<wind.flag.length;i++) {
        const angle=gust*.26+.54*Math.sin(5.16*t+phase-i*1.15);
        wind.flag[i].rotation.y=angle-previous;
        wind.flag[i].rotation.z=(i? .043:.121)*Math.sin(3.75*t+phase-i*.71);
        previous=angle;
      }
      for(let i=0;i<wind.smoke.length;i++) {
        const u=(t*.316+i*.25+phase)%1, puff=wind.smoke[i];
        puff.scale.setScalar(.004+Math.sin(Math.PI*u)*(.61+.82*u));
        puff.position.set(u*u*1.728+.094*gust*u,.59+u*2.593,.106*Math.sin(t+i));
      }
    }
  };
}

// Fly low over the water at the edges of the bay. No source, destination
// or trail that could be mistaken for a delivery.
export function gulls(parent,material) {
  const flock=group(parent);
  const flights=[-1,1].map((side,index)=>{
    const bird=group(flock);
    ball(bird,ivory,0,0,0,.114,.114,.348);
    ball(bird,ivory,0,.052,.265,.117);
    stick(bird,gold,[0,.041,.331],[0,.019,.501],.065,.01);
    ball(bird,0xd9e3dc,0,.039,-.336,.159,.037,.218);
    const wings=[-1,1].map(dir=>{
      const wing=group(bird), tip=group(wing,dir*.523,0,.102);
      ball(wing,ivory,dir*.264,0,.042,.342,.057,.188).rotation.y=-dir*.219;
      ball(tip,0xe5ebe4,dir*.221,0,-.103,.348,.046,.138).rotation.y=dir*.44;
      ball(tip,ink,dir*.523,0,-.275,.183,.031,.076).rotation.y=dir*.551;
      return {wing,tip,dir};
    });
    const mesh=bake(bird,material,wings.flatMap(w=>[w.wing,w.tip]));
    mesh.castShadow=false;
    return t=>{
      const a=t*(.281+index*.056)+index*3.7;
      bird.position.set(side*(30.7+5.19*Math.cos(a)),3.53+.68*Math.sin(2*a),-12.4+6.94*Math.sin(a));
      bird.rotation.y=Math.atan2(-side*5.19*Math.sin(a),6.94*Math.cos(a));
      bird.rotation.z=side*.235*Math.cos(a);
      const flap=Math.sin(9*t+index)*Math.max(0,Math.sin(1.62*t+index));
      for(const {wing,tip,dir} of wings) {
        wing.rotation.z=dir*(.354+.59*flap);
        tip.rotation.z=dir*(-.61+.279*flap);
      }
    };
  });
  return {flock,update(t){for(const fly of flights)fly(t);}};
}
