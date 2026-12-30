// Mechanical dragon and lion geometry from the approved study (467e572).
import {T,V,PI,tau,sin,cos,both,group,bone,ball,block,bar,plate,tuft,dye} from './forge.js';

// Shared stamped-metal construction. Local front is +Z, hinge axes are local Z.
export function metals(base){
  const enamel=(color,metalness=.561,roughness=.272)=>{
    const p=dye(base.steel,color);p.metalness=metalness;p.roughness=roughness;return p;
  };
  const diode=(color,light,power)=>{
    const p=enamel(color,.296,.183);p.emissive.setHex(light);p.emissiveIntensity=power;return p;
  };
  const ice=diode(0x68e8ff,0x00bdff,2.891),hot=diode(0xffd286,0xff4c04,2.963);
  const arc=diode(0xe2ffff,0x8cfcff,2.13);
  function powered(source,part) {
    const material=source.clone();
    material.userData.beastLight=part;
    return material;
  }
  return {...base,carbon:enamel(0x132039,.51,.354),black:enamel(0x090e18,.168,.447),
    chrome:enamel(0xd0e7ef,.824,.24),slate:enamel(0x465572,.764,.294),
    deep:enamel(0x113569),azure:enamel(0x176ecd),sky:enamel(0x39adce),
    ocean:enamel(0x175168,.68,.36),tealPlate:enamel(0x238b8d,.62,.33),underPlate:enamel(0x87aab2,.59,.42),
    magma:enamel(0xaf1828),ruby:enamel(0xf43a28),burnt:enamel(0x8e2d1c),
    copper:enamel(0xd44c16),sun:enamel(0xff9c15),topaz:enamel(0xffc53b),
    ice,hot,arc,ember:diode(0xff7d12,0xff2716,1.618),
    eyeIce:powered(ice,'eye'),eyeArc:powered(arc,'eye'),
    coreIce:powered(ice,'core'),coreHot:powered(hot,'core'),coreArc:powered(arc,'core')};
}

// Octagonal beveled profiles for machined plates and joint housings.
export function armor(p,c,x,y,z,w,h,d,cut=.26,slope=.93){
  const vs=[],idx=[];
  const ring=[[-1+cut,-1],[1-cut,-1],[1,-1+cut],[1,1-cut],[1-cut,1],[-1+cut,1],[-1,1-cut],[-1,-1+cut]];
  for(const [i,[a,b]] of [[-.5,.789],[-.336,1],[.308,slope],[.5,.824*slope]].entries()){
    for(const [u,v] of ring)vs.push(.5*w*b*u,h*a,.5*d*b*v);
    if(!i)continue;
    for(let k=0;k<8;k++){
      const m=8*(i-1)+k,n=8*(i-1)+(k+1)%8;
      idx.push(m,m+8,n,n,m+8,n+8);
    }
  }
  for(let i=1;i<7;i++)idx.push(0,i,i+1,24,25+i,24+i);
  const g=new T.BufferGeometry();
  g.setAttribute('position',new T.Float32BufferAttribute(vs,3));g.setIndex(idx);
  const shape=g.toNonIndexed();g.dispose();shape.computeVertexNormals();
  const uv=[];for(let i=0;i<shape.attributes.position.count;i++)uv.push(vs[idx[i]*3],vs[idx[i]*3+1]+.7*vs[idx[i]*3+2]);
  shape.setAttribute('uv',new T.Float32BufferAttribute(uv,2));
  const o=new T.Mesh(shape,c);p.add(o);o.position.set(x,y,z);return o;
}
export function disc(p,c,x,y,z,r,h,n=14){
  return bar(p,c,[x,y,z-h*.5],[x,y,z+h*.5],r,r,n);
}
export function hub(p,m,x,y,z,r,paint=m.chrome,glow=m.ice,axis=0){
  const g=group(p,x,y,z);g.rotation.y=axis;g.scale.setScalar(r);
  disc(g,m.black,0,0,0,1,.32);
  disc(g,paint,0,0,.193,.836,.123);
  disc(g,m.carbon,0,0,.282,.676,.104);
  disc(g,glow,0,0,.346,.459,.083,10);
  disc(g,m.silver,0,0,.413,.262,.104,6);
  return g;
}
export function reactor(p,m,x,y,z,r,hot=false,axis=0,joint){
  const g=group(p,x,y,z);g.rotation.y=axis;g.scale.setScalar(r);
  const light=joint?(hot?m.coreHot:m.coreIce):(hot?m.hot:m.ice);
  disc(g,m.black,0,0,0,1,.292,24);
  disc(g,m.chrome,0,0,.149,.941,.124,24);
  disc(g,m.carbon,0,0,.231,.844,.077,24);
  disc(g,light,0,0,.273,.712,.079,24);
  disc(g,m.dark,0,0,.314,.637,.057,24);
  for(let j=0;j<10;j++){
    const slat=group(g);slat.rotation.z=j*tau/10;
    block(slat,j%2?m.chrome:m.gold,0,.757,.331,.111,.248,.063).rotation.z=.36;
    block(slat,light,0,.527,.354,.064,.114,.025).rotation.z=.39;
  }
  const glow=joint?bone(g,joint,0,0,.353):g;
  const offset=joint?.353:0;
  ball(glow,light,0,0,.353-offset,.422,.422,.184,16);
  ball(glow,joint?m.coreArc:m.arc,0,0,.458-offset,.271,.271,.095,12);
  return g;
}
function link(p,m,a,b,r,paint,trim){
  const start=V(...a),end=V(...b),D=end.clone().sub(start),length=D.length();
  const g=group(p,...a);
  g.quaternion.setFromUnitVectors(V(0,1,0),D.normalize());
  bar(g,m.carbon,[0,0,0],[0,length,0],r*.727,r*.618,10);
  armor(g,paint,0,length*.469,0,2*r,length*.72,1.819*r,.496,.805);
  bar(g,trim,[0,length*.698,0],[0,length*.789,0],r*.863,r*.795,10);
  block(g,m.carbon,0,length*.417,.869*r,r*.622,length*.361,r*.095);
  block(g,m.chrome,0,length*.434,.923*r,r*.168,length*.253,r*.038);
  return g;
}
function foot(p,m,x,y,z,w,c){
  const g=group(p,x,y,z);g.scale.setScalar(w);
  armor(g,m.carbon,0,.101,0,.889,.196,1.017,.462);
  armor(g,c,0,.311,-.075,.957,.384,.965,.37,.831);
  for(let i=-1;i<=1;i++){
    armor(g,m.silver,.278*i,.168,.409-.063*Math.abs(i),.257,.295,.471,.352);
    bar(g,m.chrome,[.274*i,.156,.576-.062*Math.abs(i)],[.321*i,.024,.889-.104*Math.abs(i)],.1,.006,7);
  }
  block(g,m.ice,0,.36,.398,.279,.036,.038);
  return g;
}
function wing(p,m,s,light){
  const g=bone(p,s<0?'wingRight':'wingLeft',s*.584,.641,-.277);g.rotation.y=-s*.26;
  const wrist=[s*1.637,2.717,-.171],elbow=[s*.63,1.09,0];
  const ends=[[3.681,1.184],[3.137,.073],[2.396,-.515],[1.594,-.777],[.412,-.548]];
  for(let i=0;i<4;i++){
    const a=ends[i],b=ends[i+1],mid=[(a[0]+b[0])*.469,(a[1]+b[1])*.5+.444];
    const coords=[wrist.slice(0,2),[s*a[0],a[1]],[s*mid[0],mid[1]],[s*b[0],b[1]]];
    plate(g,m.carbon,-.236,coords,.089,.016);
    const inset=(scale,pts=coords)=>{
      const av=pts.reduce(([x,y],[u,v])=>[x+u/pts.length,y+v/pts.length],[0,0]);
      return pts.map(([x,y])=>[av[0]+scale*(x-av[0]),av[1]+scale*(y-av[1])]);
    };
    plate(g,i%2?m.magma:m.ruby,-.13,inset(.946),.04,.016);
    const stripe=(a,b,v)=>[a[0]*(1-v)+b[0]*v,a[1]*(1-v)+b[1]*v];
    const [u,v,w,q]=inset(.814);
    for(const k of light?[]:[.311,.557,.741]){
      const l=stripe(u,v,k),r=stripe(u,q,k),t=stripe(u,w,k);
      for(const point of [l,r])bar(g,m.burnt,[...point,-.081],[...t,-.081],.019,.019,5);
    }
    if(!light)plate(g,m.ruby,-.061,[stripe(u,v,.31),stripe(u,v,.794),stripe(u,w,.747),stripe(u,q,.764),stripe(u,q,.661)],.028,0);
    bar(g,m.hot,[...stripe(u,v,.495),-.024],[...stripe(u,v,.82),-.024],.019,.012,6);
  }
  for(const [x,y] of ends){
    const a=[s*x,y,-.087];
    bar(g,m.deep,wrist,a,.119,.061,8);
    if(!light)bar(g,m.chrome,[wrist[0],wrist[1],-.055],[s*x,y,-.023],.036,.017,6);
    bar(g,m.gold,a,[s*(x+.044),y-.213,-.089],.089,.004,7);
  }
  link(g,m,[0,0,0],elbow,.237,m.azure,m.gold);
  link(g,m,elbow,wrist,.204,m.deep,m.silver);
  link(g,m,wrist,[s*2.676,2.196,-.154],.173,m.azure,m.silver);
  bar(g,m.deep,[s*2.601,2.239,-.168],[s*3.733,1.118,-.081],.164,.011,8);
  bar(g,m.gold,wrist,[s*1.862,3.256,-.192],.152,.009,8);
  hub(g,m,s*.631,1.09,.126,.223,m.silver);
  hub(g,m,s*1.637,2.717,.008,.257,m.gold);
  return g;
}
function drakeHead(p,m){
  const h=bone(p,'head',.291,2.661,.332);h.rotation.set(.107,.427,-.111,'YXZ');
  armor(h,m.deep,0,.013,-.09,1.796,1.281,1.664,.488);
  armor(h,m.azure,0,.36,.034,1.685,.694,1.625,.496,.716);
  for(const s of both){
    const horn=group(h,s*.487,.426,-.226);
    bar(horn,m.carbon,[0,0,0],[s*.137,.232,-.192],.277,.247,10);
    bar(horn,m.gold,[s*.095,.184,-.15],[s*.193,.306,-.245],.253,.181,10);
    bar(horn,m.chrome,[s*.158,.241,-.197],[s*.382,.926,-.479],.203,.012,9);
    plate(h,m.deep,-.211,[[s*.641,.22],[s*1.397,.471],[s*1.002,-.141],[s*1.193,-.436],[s*.559,-.333]],.211,.037);
    plate(h,m.azure,.036,[[s*.744,.167],[s*1.236,.381],[s*.873,-.157],[s*1.018,-.305],[s*.759,-.253]],.052,.021);
    hub(h,m,s*.879,-.154,.168,.316,m.sky,m.ice,s*1.305);
    const cheek=group(h,s*.678,-.181,.449);cheek.rotation.y=s*.571;
    armor(cheek,m.sky,0,0,0,.547,.491,.561,.396);
    for(let k=0;k<3;k++)block(cheek,m.carbon,s*(.122-.115*k),-.054,.288,.061,.171,.034).rotation.z=-s*.341;
    const face=bone(h,s<0?'eyeRight':'eyeLeft',s*.491,.081,.676);face.rotation.y=s*.498;
    const points=[[-.289,.081],[.251,.22],[.337,.136],[.182,-.096],[-.089,-.142],[-.227,-.071]];
    const eye=(paint,z,scale)=>plate(face,paint,z,points.map(([x,y])=>[x*s*scale,y*scale]),.055,.016);
    eye(m.carbon,.005,1.209);eye(m.gold,.071,1);eye(m.eyeIce,.132,.796);
    bar(face,m.eyeArc,[-s*.146,.009,.202],[s*.136,.054,.202],.036,.053,6);
    plate(face,m.azure,.112,[[-s*.316,.074],[s*.326,.24],[s*.453,.431],[s*.056,.403],[-s*.294,.259]],.121,.024);
    bar(face,m.silver,[-s*.265,.139,.243],[s*.298,.278,.243],.027,.018,7);
  }
  for(let j=0;j<3;j++){
    const spike=group(h,0,.566-j*.045,.372-j*.39);spike.rotation.x=-.436;
    armor(spike,j===1?m.magma:m.ruby,0,.227+j*.05,0,.283,.521+.119*j,.371,.333,.33);
    block(spike,m.hot,0,.228,.128,.042,.249,.024).rotation.x=-.26;
  }
  armor(h,m.carbon,0,-.366,.948,1.068,.281,1.167,.34);
  armor(h,m.azure,0,-.133,1.042,1.23,.461,1.087,.369,.904);
  armor(h,m.deep,0,-.177,1.397,1.126,.263,.501,.287,.938);
  armor(h,m.azure,0,.131,.719,.513,.616,.495,.282,.794).rotation.x=-.548;
  const jaw=bone(h,'jaw',0,-.539,.35);
  armor(jaw,m.gold,0,0,.579,1.056,.218,1.165,.318);
  for(const s of both){
    const nostril=group(h,s*.281,-.098,1.632);nostril.rotation.x=-.318;
    disc(nostril,m.slate,0,0,0,.139,.056,8);
    disc(nostril,m.black,0,0,.034,.097,.036,8);
    block(nostril,m.ice,0,-.013,.059,.111,.024,.013);
    bar(h,m.silver,[s*.451,-.284,1.493],[s*.476,-.742,1.441],.11,.009,10);
    for(let j=0;j<3;j++)bar(h,m.chrome,[s*.561,-.298,.79+j*.174],[s*.54,-.448,.804+j*.174],.05,.005,6);
    bar(h,m.ice,[s*.571,-.367,.788],[s*.553,-.367,1.372],.016,.016,6);
  }
  return h;
}

export function dragonShape(m,light=false){
  const root=group(),body=bone(root,'body',0,1.672,0);
  armor(body,m.carbon,0,.033,0,2.014,2.397,1.679,.536,.932);
  for(let j=0;j<4;j++){
    const scale=.822+.18*sin(.224+j*.749);
    armor(body,j%2?m.gold:m.topaz,0,-.907+.301*j,.405,1.764*scale,.367,1.245,.526,.91);
    block(body,m.dark,0,-.877+.301*j,1.031,.449,.043,.047);
  }
  for(const s of both){
    wing(body,m,s,light);
    const hip=group(body,s*.991,-.691,.038);
    armor(hip,m.deep,0,.059,0,1.014,1.498,1.113,.492,.841);
    armor(hip,m.azure,s*.151,.068,.112,.893,1.022,1.044,.432,.922);
    hub(hip,m,s*.562,.051,.142,.333,m.chrome,m.ice,s*1.257);
    for(let k=0;k<3;k++)block(hip,k===0?m.ice:m.dark,0,.186-.116*k,.626,.376-.046*k,.041,.028).rotation.z=-s*.271;
    foot(body,m,s*1.123,-1.576,.422,.905,m.deep);
    const shoulder=[s*.81,.522,.462],elbow=[s*.813,-.303,.777],ankle=[s*.631,-1.244,1.199];
    link(body,m,shoulder,elbow,.321,m.deep,m.chrome);
    link(body,m,elbow,ankle,.276,m.azure,m.gold);
    hub(body,m,s*.829,-.309,.892,.262,m.steel,m.ice,s*.861);
    foot(body,m,s*.584,-1.598,1.32,.781,m.azure);
    const chest=group(body,s*.635,.578,.591);chest.rotation.z=-s*.393;chest.rotation.y=s*.33;
    armor(chest,m.azure,0,0,0,1.119,.874,.97,.435,.832);
    armor(chest,m.deep,0,-.056,.411,.963,.497,.276,.245);
    for(let i=0;i<3;i++)block(chest,i===0?m.ice:m.chrome,s*.086,.088-.128*i,.552,.612-.071*i,.046,.025);
  }
  reactor(body,m,0,.361,1.033,.501,false,0,'coreGlow');
  const neck=bone(body,'neck',0,.774,0);
  const path=[[0,0,0,.705],[.009,1.087,-.176,.562],[.33,2.277,.197,.481],[.344,2.547,.52,.511]];
  tuft(neck,m.carbon,path,19,12);
  for(let i=0;i<7;i++){
    const t=i/6,sect=group(neck,.313*t*t,.172+2.117*t,-.156*sin(PI*t)+.245*t*t);
    sect.rotation.x=-.253+.775*t;sect.rotation.z=-.193*t;
    sect.scale.setScalar(1-.192*t);
    armor(sect,m.azure,0,0,0,1.39,.451,1.264,.531,.935);
    armor(sect,m.gold,0,-.046,.447,.841,.39,.594,.32,.873);
    for(const s of both){
      block(sect,m.ice,s*.475,-.124,.552,.173,.041,.039).rotation.y=s*.653;
      if(!light)bar(sect,m.deep,[s*.47,0,-.14],[s*.748,.156,-.593],.184,.011,7);
    }
  }
  drakeHead(neck,m);
  const points=[[0,0,0],[-1.271,-.187,-.562],[-2.499,-.232,.053],[-2.836,-.351,1.48],[-2.427,-.459,2.284],[-1.422,-.49,2.643]];
  const tail=bone(body,'tail',0,-.864,-.348),curve=new T.CatmullRomCurve3(points.map(p=>V(...p)));
  const links=light?9:16;
  for(let i=0;i<links;i++){
    const p=curve.getPointAt(i/links),q=curve.getPointAt((i+1)/links),r=.451-.302*i/links;
    bar(tail,m.carbon,p.toArray(),q.toArray(),r*.794,r*.762,9);
    const seg=group(tail,...p.lerp(q,.5).toArray());
    seg.quaternion.setFromUnitVectors(V(0,1,0),curve.getTangentAt((i+.5)/links));
    armor(seg,i%3===0?m.deep:m.azure,0,0,0,2*r,.437,2*r,.528,.882);
    bar(seg,i%4===0?m.ice:m.silver,[0,.128,0],[0,.16,0],r*.899,r*.889,9);
  }
  armor(tail,m.ruby,-1.223,-.488,2.632,.509,.779,.451,.468,.214).rotation.z=-1.496;
  return root;
}

function crown(p,m,light){
  // Staggered radial locks made of folded copper, with a darker inset on the leading edge.
  for(let j=0;j<14;j++){
    const a=j*tau/14, g=group(p,0,0,-.139);
    g.rotation.z=a;
    const h=1.184+.086*cos(a*4),w=.313+.041*sin(a);
    const blade=(z,paint,H,W,offset=0)=>{
      const points=[[-.531*W,.342],[W,.496],[W*1.109,.766],[offset,H],[-.884*W,H*.675]];
      plate(g,paint,z,points,.151,.029);
    };
    blade(-.331,m.burnt,h+.104,w*1.12,.118);
    if(!light)blade(-.139,j%2?m.copper:m.magma,h,w,.106);
    const fold=group(g,0,.514,-.118);
    fold.rotation.x=-.792;
    if(!light)armor(fold,j%2?m.copper:m.burnt,0,.24,0,.46,.832,.353,.425,.438);
    if(!light)blade(.048,j%2?m.copper:m.burnt,h-.111,w*.819,.137);
    plate(g,m.sun,.248,[[-.169,.537],[.162,.504],[.186,.823],[.127,h-.198],[-.148,.832]],.037,.011);
    plate(g,m.dark,.297,[[-.051,.698],[.059,.671],[.105,h-.301]],.016,0);
    if(!light)bar(g,j%2?m.hot:m.gold,[.024,.701,.322],[.077,h-.343,.322],.024,.008,6);
    // Secondary lock on the outside circumference, visible in a three-quarter view.
    const vane=group(g,0,.72,-.208);vane.rotation.y=PI/2;
    const layer=(paint,f,z)=>{
      const line=[[-.531,-.201],[.217,-.235],[.794,.012],[.456,.129],[.718,.326],[.009,.531],[-.233,.403]];
      return plate(vane,paint,z,line.map(([x,y])=>[x*f,y*f]),.059,.019);
    };
    if(!light||j%2===0)layer(j%2?m.copper:m.burnt,1,-.104);
    if(!light)layer(j%2?m.burnt:m.copper,.904,-.012);
    const ridge=group(g,0,.876,-.316);ridge.rotation.x=-.393;
    if(!light) {
      armor(ridge,j%2?m.copper:m.burnt,0,.051,0,.478,.561,.6,.347,.026);
      bar(ridge,m.sun,[0,.191,.134],[0,.311,.013],.059,.017,6);
      bar(ridge,m.burnt,[0,.006,.039],[0,.35,-.104],.131,.005,6);
    }
  }
}
function lionHead(body,m,light){
  const h=bone(body,'head',0,.538,.499);h.rotation.y=-.157;
  h.scale.set(.922,.917,.915);
  crown(h,m,light);
  armor(h,m.burnt,0,.029,.056,1.663,1.664,1.141,.534,.893);
  armor(h,m.sun,0,.023,.282,1.522,1.473,1.111,.561,.961);
  armor(h,m.topaz,0,.473,.451,1.312,.624,.947,.51,.657);
  const bridge=group(h,0,.269,.795);bridge.rotation.x=-.195;
  plate(bridge,m.gold,.01,[[0,-.392],[-.244,.211],[0,.496],[.244,.211]],.081,.027);
  plate(bridge,m.carbon,.106,[[0,-.146],[-.133,.241],[0,.394],[.133,.241]],.051,.014);
  plate(bridge,m.hot,.169,[[0,-.014],[-.067,.211],[0,.292],[.067,.211]],.021,.008);
  for(const s of both){
    const ear=group(h,s*.732,.728,.103);ear.rotation.y=s*.356;
    disc(ear,m.sun,0,0,0,.28,.216,12);
    disc(ear,m.carbon,0,0,.126,.201,.094,12);
    disc(ear,m.copper,0,0,.197,.124,.063,9);
    disc(ear,m.hot,0,0,.239,.061,.021,9);
    const cheek=group(h,s*.594,-.118,.565);cheek.rotation.y=s*.794;
    armor(cheek,m.topaz,0,0,0,.487,.688,.441,.417,.964);
    for(let j=0;j<3;j++)block(cheek,m.burnt,s*.052,-.156+.102*j,.232,.288-.047*j,.035,.019).rotation.z=s*.491;
    const eye=bone(h,s<0?'eyeRight':'eyeLeft',s*.337,.17,.784);eye.rotation.y=s*.515;
    const cut=(paint,z,f)=>plate(eye,paint,z,[[-.214,.013],[.252,.162],[.293,.057],[.086,-.122],[-.091,-.116]].map(([x,y])=>[s*x*f,y*f]),.038,.016);
    cut(m.burnt,0,1.36);cut(m.carbon,.052,1.167);cut(m.eyeIce,.106,.839);
    bar(eye,m.eyeArc,[-s*.108,-.006,.165],[s*.154,.038,.165],.024,.043,7);
    plate(eye,m.sun,.106,[[-s*.213,.036],[s*.287,.207],[s*.333,.299],[s*.011,.246],[-s*.269,.143]],.062,.019);
    bar(eye,m.burnt,[-s*.202,.073,.194],[s*.316,.251,.194],.038,.026,8);
    const muzzle=group(h,s*.237,-.151,.944);muzzle.rotation.y=s*.246;
    armor(muzzle,m.chrome,0,0,0,.519,.431,.481,.51,.919);
    for(let j=0;j<3;j++){
      const origin=[s*(.134+.021*j),.062-.076*j,.243];
      if(!light)disc(muzzle,m.carbon,...origin,.031,.027,8);
      bar(muzzle,m.silver,origin,[s*(.642-.052*j),.178-.198*j,.411],.019,.003,5);
    }
    bar(h,m.chrome,[s*.314,-.239,1.091],[s*.279,-.668,1.129],.109,.004,10);
  }
  armor(h,m.black,0,-.354,.798,.746,.352,.608,.449);
  const jaw=bone(h,'jaw',0,-.515,.582);
  armor(jaw,m.silver,0,0,.220,.724,.236,.598,.413,1.166);
  plate(h,m.carbon,1.151,[[0,-.188],[-.192,-.031],[-.126,.061],[.126,.061],[.192,-.031]],.117,.022);
  for(const s of both)block(h,m.slate,s*.078,-.035,1.291,.058,.033,.011).rotation.z=.261*s;
  return h;
}
function lionLeg(p,m,s,k){
  const front=k===1,x=front?.535:.453;
  const g=group(p,s*x,0,k*1.034);
  const hip=[0,1.373,front?.066:-.03],knee=[s*.095,.803,front?-.133:.143],ankle=[s*.042,.311,-.076];
  link(g,m,hip,knee,.392,m.sun,m.chrome);
  link(g,m,knee,ankle,.246,m.slate,m.gold);
  armor(g,m.sun,s*.066,1.11,0,.689,.841,.815,.46,1.027);
  armor(g,m.topaz,s*.064,.601,.124,.475,.446,.394,.326,1.178);
  hub(g,m,s*.397,1.231,.001,.271,m.burnt,m.hot,s*PI/2);
  hub(g,m,s*.299,.764,front?-.144:.119,.182,m.chrome,m.ice,s*PI/2);
  for(let i=-1;i<=1;i++)block(g,m.deep,s*.407,1.056+.07*i,.219,.022,.027,.187).rotation.x=.289;
  const paw=foot(g,m,s*.041,0,.042,.726,m.silver);
  paw.scale.y=.681;
}
export function lionShape(m,light=false){
  const root=group(),chassis=bone(root,'chassis',0,0,0),body=bone(chassis,'body',0,1.352,0);
  armor(body,m.carbon,0,.051,-.113,1.309,1.259,2.945,.39);
  for(let i=0;i<5;i++){
    const z=-1.289+i*.446;
    const rib=group(body,0,.014,z);rib.rotation.x=-.133;
    armor(rib,i%2?m.copper:m.burnt,0,.036,0,1.359,1.324,.607,.481,1.056);
    armor(rib,m.sun,0,.163,.04,1.419,1.106,.476,.386,1.052);
    for(const s of both){
      const guard=group(rib,s*.701,.157,-.011);guard.rotation.y=s*PI/2;
      plate(guard,m.topaz,.006,[[-.236,.258],[.064,.444],[.221,.318],[.187,-.193],[-.136,-.423]],.041,.019);
      if(!light)bar(guard,m.burnt,[-.099,-.298,.071],[-.184,.195,.071],.033,.034,6);
      if(!light)bar(guard,m.hot,[-.094,-.164,.091],[-.129,.099,.091],.017,.017,6);
    }
  }
  armor(body,m.sun,0,0,.71,1.543,1.462,1.196,.511);
  for(const s of both){
    for(const k of both)lionLeg(chassis,m,s,k);
    reactor(body,m,s*.806,.085,.267,.366,true,s*PI/2,s<0?'coreGlowRight':'coreGlowLeft');
  }
  for(let i=0;i<3;i++){
    armor(body,i===1?m.copper:m.burnt,0,-.206+i*.132,1.435,.77+.097*i,.198,.205,.35);
    block(body,i===1?m.hot:m.gold,0,-.198+i*.132,1.542,.446+.069*i,.035,.017);
  }
  const neck=bone(body,'neck',0,.31,.712);
  lionHead(neck,m,light);
  const tail=bone(body,'tail',0,.191,-1.387);
  const points=[[0,0,0],[.086,-.071,-.998],[-.188,.687,-1.816],[-.163,1.271,-1.673]];
  const curve=new T.CatmullRomCurve3(points.map(p=>V(...p)));
  const links=light?7:11;
  for(let i=0;i<links;i++){
    const p=curve.getPointAt(i/links),q=curve.getPointAt((i+1)/links);
    const r=.149-.063*i/links;
    bar(tail,m.slate,p.toArray(),q.toArray(),r*.911,r*.828,9);
    bar(tail,m.sun,p.clone().lerp(q,.061).toArray(),p.clone().lerp(q,.819).toArray(),r*1.117,r,9);
    ball(tail,i%3===0?m.hot:m.burnt,...p.toArray(),r*.976,r*.976,r*.976,8);
  }
  const tip=group(tail,-.163,1.388,-1.631);tip.rotation.x=.498;
  armor(tip,m.burnt,0,0,0,.435,.552,.463,.466,.516);
  for(let i=0;i<5;i++){
    const shard=group(tip);shard.rotation.y=i*tau/5;
    armor(shard,m.copper,0,.044,.139,.154,.51,.159,.363,.046).rotation.x=-.356;
  }
  bar(tip,m.hot,[0,.137,0],[0,.398,0],.118,.001,7);
  reactor(tip,m,-.167,-.014,-.023,.112,true,-1.464);
  return root;
}
