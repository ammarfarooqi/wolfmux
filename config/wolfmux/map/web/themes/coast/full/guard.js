import {grasp,signal} from './joints.js';
import {compact,T,V,PI,tau,sin,cos,both,group,bone,mesh,ball,block,bar,thread,plate,surface,shell,rim,star,blend,weld} from './forge.js';

function helmet(h,m){
  // The black inner hood is visible only through the slit between the
  // articulated bevor and the scalloped crown.
  ball(h,m.black,0,0,0,.632,.61,.609,40);
  shell(h,m.steel,[[-.294,.599,.555],[-.193,.678,.627],[.181,.691,.646],
    [.342,.639,.581],[.514,.494,.45],[.624,.295,.283],[.679,.019,.017]],48,.973,tau-.973);
  shell(h,m.silver,[[.145,.692,.647,0,-.044],[.211,.688,.641],[.351,.644,.607],
    [.476,.569,.529],[.596,.421,.392],[.669,.263,.248],[.701,.02,.02]],48);
  // Curved brass eyebrow, low at the centre and raised by the temples.
  function brow(a){return .111+.179*Math.abs(sin(a))**1.34;}
  for(const [metal,y,depth,r] of [[m.shade,0,.113,.701],[m.gold,-.014,.047,.714],[m.silver,.065,.027,.714]]){
    surface(h,metal,48,2,(u,v)=>{
      const a=(u-.5)*2.743;
      return [(r+.006*sin(PI*v))*sin(a),brow(a)+y+depth*v,(r-.031+.014*sin(PI*v))*cos(a)];
    });
  }
  for(const d of both){
    const orb=bone(h,'orb'+d,d*.235,.014,.571);
    orb.rotation.y=d*.35;orb.rotation.z=d*.231;
    ball(orb,m.glow,0,.012,.021,.121,.123,.038,24);
    ball(orb,m.eye,0,.009,.042,.099,.101,.026,24);
    const iris=bone(orb,'eye'+d,0,.007,.071);
    ball(iris,m.teal,0,0,0,.047,.075,.019,20);
    ball(iris,m.black,0,.003,.013,.032,.061,.012,16);
    ball(iris,m.eye,-.016,.034,.026,.014,.015,.008,12);
    const brow=bone(h,'brow'+d,d*.236,.119,.647);
    ball(brow,m.black,0,0,0,.176,.047,.041,20);
    const lid=bone(h,'lid'+d,d*.235,-.089,.653);
    ball(lid,m.black,0,0,0,.141,.049,.026);
    const cheek=group(h,d*.638,-.066,-.017);
    cheek.rotation.z=-d*PI/2;
    for(const [metal,y,r,len] of [[m.dark,0,.277,.127],[m.gold,.076,.219,.056],[m.shade,.122,.182,.049],[m.silver,.16,.101,.051]])
      bar(cheek,metal,[0,y,0],[0,y+len,0],r,r*.947,16);
    for(let i=0;i<5;i++)ball(cheek,m.brass,.139*sin(tau*i/5),.184,.139*cos(tau*i/5),.027,.021,.027,8);
  }
  // A fluted, pointed lower face with real recessed ventilation slots.
  const mask=(a,y,lift=0)=>{
    const r=.471+.196*y+.056*sin(PI*y)+lift;
    return [r*sin(a),-.567+.437*y+.113*(1-cos(a))+.044*y*cos(2*a),
      r*cos(a)+.136*Math.exp(-Math.abs(a)*1.969)+.024];
  };
  surface(h,m.steel,48,9,(u,v)=>mask((u-.5)*2.964,v));
  for(const [v,r,metal] of [[.999,.031,m.gold],[.899,.013,m.shade],[.046,.027,m.brass]]){
    thread(h,metal,Array.from({length:25},(_,i)=>mask((i-12)*.12,v,.013)),r,38);
  }
  for(const d of both){
    for(let i=0;i<4;i++){
      const a=d*(.239+.198*i);
      thread(h,m.dark,[mask(a,.197,.006),mask(a,.483,.009),mask(a,.736,.006)],.036,9,8);
      thread(h,m.black,[mask(a,.208,.023),mask(a,.492,.023),mask(a,.731,.023)],.023,9,8);
    }
    for(let i=0;i<3;i++)ball(h,m.gold,...mask(d*1.215,.245+.26*i,.022),.033,.031,.031,9);
    thread(h,m.gold,[[d*.052,.169,.673],[d*.071,.453,.57],[d*.078,.648,.298],[d*.078,.722,0],[d*.069,.59,-.36]],.022,22);
    for(let i=0;i<4;i++){
      const a=d*(.254+i*.274);
      ball(h,m.brass,.715*sin(a),brow(a)+.052,.688*cos(a),.026,.025,.028,10);
    }
  }
  thread(h,m.gold,[[0,-.509,.651],[0,-.307,.779],[0,-.094,.847]],.031,15);
  const crest=group(h,0,.281,.657);
  crest.rotation.x=-.417;
  star(crest,m.gold,0,0,0,.197);
  ball(crest,m.teal,0,0,.039,.066,.081,.037);
  ball(crest,m.gem,0,.01,.069,.034,.042,.016,10);
  for(const [y,r] of [[.662,.196],[.748,.136],[.826,.156]])bar(h,m.brass,[0,y,-.045],[0,y+.07,-.045],r,r*.9,24);
}

function plume(h,m){
  const root=bone(h,'plume',0,.821,-.046),tip=bone(root,'plumeTip',0,.429,-.547);
  const line=new T.CatmullRomCurve3([[0,0,0],[-.031,.321,.059],[.032,.578,-.222],
    [.237,.629,-.649],[.396,.398,-1.05],[.412,-.051,-1.242],[.277,-.383,-1.302]].map(p=>V(...p)));
  const layers=m.compact?12:19;
  for(let i=0;i<layers;i++){
    const a=tau*i/layers;
    const petal=surface(root,[m.scarlet,m.red,m.wine,m.red,m.red][i%5],m.compact?4:6,m.compact?14:23,(u,v)=>{
      const tipLength=.704+.287*(.5+.5*cos(3.373*i));
      const t=v*tipLength;
      const c=line.getPoint(t),dir=line.getTangent(t),l=V(1,0,0).cross(dir).normalize();
      const breadth=.056+.187*sin(t*PI)**.76;
      const b=a+(u-.5)*(m.compact?.814:.57)*(1-v**4)+.714*t;
      const quill=breadth*(1+.249*(1-(u*2-1)**2)+.084*sin(3.724*i)+.043*sin(72*v));
      c.addScaledVector(l,quill*cos(b)).addScaledVector(V(1,0,0),quill*1.315*sin(b)+.275*t);
      return c.toArray();
    });
    blend(petal,tip,(_,v)=>v*v);
  }
}

function torso(t,m){
  shell(t,m.dark,[[-.292,.438,.364],[.051,.484,.373],[.49,.608,.438],[.895,.391,.345]],32);
  for(let i=0;i<3;i++){
    const y=-.112+.126*i;
    shell(t,i%2?m.shade:m.steel,[[y,.531,.416,0,-.059],[y+.064,.524,.415],[y+.198,.447,.356]]);
    rim(t,m.brass,y,.529,.416,.014,0,-.057);
  }
  shell(t,m.steel,[[.187,.493,.413,0,-.145],[.292,.601,.482,0,-.139],[.507,.699,.548,0,-.034],
    [.662,.718,.491],[.821,.517,.354],[.868,.332,.305]],40);
  rim(t,m.gold,.222,.54,.457,.021,0,-.145,40);
  for(const d of both){
    thread(t,m.shade,[[0,.117,.448],[d*.282,.291,.447],[d*.483,.591,.382],[d*.442,.747,.312]],.019,21);
    thread(t,m.gold,[[0,.124,.456],[d*.268,.292,.454],[d*.464,.602,.396],[d*.441,.742,.323]],.013,21);
    if(!m.tech)for(let i=0;i<4;i++){
      const a=.654+i*.183;
      ball(t,m.gold,d*.638*sin(a),.271-.134*cos(a),.51*cos(a),.026,.026,.026,9);
    }
  }
  if(m.tech)for(const d of both){
    thread(t,m.carbon,[[d*.312,.741,.366],[d*.434,.591,.418],[d*.401,.422,.431],[d*.34,.31,.429]],.019);
    thread(t,m.diode,[[d*.381,.649,.431],[d*.399,.581,.458],[d*.396,.512,.467]],.018);
  }
  const badge=group(t,0,.478,.538);
  badge.rotation.x=-.052;
  plate(badge,m.gold,0,[[-.224,.112],[-.136,.191],[.136,.191],[.224,.112],[.152,-.115],[0,-.232],[-.152,-.115]],.019,.016);
  plate(badge,m.teal,.023,[[-.197,.106],[-.124,.167],[.124,.167],[.197,.106],[.126,-.096],[0,-.201],[-.126,-.096]],.013,.011);
  star(badge,m.gold,0,0,.051,.162);
  ball(badge,m.gem,0,0,.081,.047,.051,.027);
  for(let i=0;i<3;i++){
    const y=.779+.083*i;
    const wrap=rim(t,i===1?m.red:m.wine,y,.481-i*.049,.366,.081,-.003,.037);
    wrap.rotation.z=i===1?-.124:.106;
  }
}

function belt(p,m){
  shell(p,m.glove,[[.126,.537,.434],[.149,.571,.455],[.328,.537,.425],[.343,.513,.402]]);
  for(const y of [.158,.314])rim(p,m.leather,y,y<.2?.57:.544,y<.2?.452:.433,.014);
  block(p,m.gold,0,.241,.457,.328,.224,.076,.024);
  block(p,m.dark,0,.241,.499,.245,.139,.022,.009);
  star(p,m.gold,0,.245,.516,.079);
  for(const d of both){
    const bag=group(p,d*.449,.144,.287);
    bag.rotation.y=d*.752;bag.rotation.z=-d*.082;
    block(bag,m.glove,0,0,0,.312,.312,.171,.061);
    block(bag,m.leather,0,.062,.071,.317,.174,.077,.031);
    if(m.tech)block(bag,m.diode,0,.043,.113,.174,.031,.018);
    else ball(bag,m.brass,0,.034,.124,.041,.039,.012);
    for(let i=0;i<7;i++)block(bag,m.thread,-.117+.039*i,-.006,.113,.022,.009,.007);
  }
}

function leg(p,m,d){
  const thigh=bone(p,'hip'+d,d*.321,-.047,0);
  const shin=bone(thigh,'knee'+d,0,-.582,0),foot=bone(shin,'foot'+d,0,-.582,0);
  bar(thigh,m.glove,[0,0,0],[0,-.598,0],.224,.185,24);
  const skirt=group(thigh,d*.102,-.127,.084);
  skirt.rotation.z=d*.22;
  for(let i=0;i<3;i++){
    const y=-.311+.141*i;
    shell(skirt,i===2?m.steel:m.shade,[[y,.298,.306,0,-.039],[y+.126,.279,.281],[y+.191,.228,.205]],24,-1.262,1.906);
    thread(skirt,i===0?m.gold:m.silver,Array.from({length:16},(_,k)=>{
      const a=-1.262+k*.204;
      return [.298*sin(a),y-.039*cos(a),.306*cos(a)];
    }),.014);
    if(m.tech)block(skirt,m.carbon,d*.084,y+.064,.298,.211,.024,.024);
    else ball(skirt,m.brass,d*.138,y+.035,.257,.026,.026,.026,8);
  }
  ball(shin,m.dark,0,.013,.006,.222,.214,.225);
  ball(shin,m.steel,0,-.002,.144,.231,.235,.164);
  star(shin,m.gold,0,.002,.305,.111);
  shell(shin,m.steel,[[-.562,.175,.156],[-.479,.18,.169],[-.22,.213,.218],[-.101,.214,.185]],24);
  for(const [y,w,c] of [[-.487,.181,m.brass],[-.232,.213,m.shade]])rim(shin,c,y,w,w,.029);
  block(foot,m.dark,0,-.119,.117,.455,.146,.757,.06);
  block(foot,m.leather,0,-.039,.128,.448,.205,.731,.093);
  block(foot,m.shade,0,-.073,.38,.462,.196,.33,.085);
  block(foot,m.brass,0,-.101,.413,.464,.037,.282,.018);
  for(let i=0;i<4;i++){
    const z=.381-.115*i;
    block(foot,i%2?m.steel:m.silver,0,-.014+.044*i,z,.461,.151,.174,.064);
    if(!m.tech)for(const s of both)ball(foot,m.brass,s*.217,-.016+.044*i,z,.022,.025,.022,8);
    thread(foot,i===0?m.brass:m.silver,[[-.189,.017+.043*i,z+.059],[0,.062+.044*i,z+.068],[.189,.017+.043*i,z+.059]],.012);
  }
  return {thigh,shin,foot};
}

function arm(t,m,d){
  const shoulder=bone(t,'shoulder'+d,d*.705,.689,0);
  const elbow=bone(shoulder,'elbow'+d,0,-.547,0);
  const hand=bone(elbow,'hand'+d,0,-.492,0);
  bar(shoulder,m.glove,[0,0,0],[0,-.555,0],.207,.174);
  const cap=bone(t,'cap'+d,d*.705,.689,0);
  for(let i=0;i<3;i++){
    const y=-.317+.13*i,w=.324+.027*i;
    shell(cap,i===2?m.teal:m.steel,[[y,w,.369],[y+.066,w,.379],[y+.202,w*.788,.313],
      [y+.308,w*.451,.169],[y+.356,.012,.012]],32);
    rim(cap,i===2?m.gold:m.shade,y,w,.368,.023);
  }
  if(m.tech){
    for(const side of both){
      thread(cap,m.carbon,[[side*.281,.009,.245],[side*.227,.131,.222],[side*.117,.244,.139]],.013);
      thread(cap,m.diode,[[side*.261,-.112,.254],[side*.167,-.116,.339],[0,-.112,.381]],.016);
    }
    block(cap,m.hot,0,.053,.363,.192,.043,.017);
  }else for(let i=0;i<10;i++){
    const a=i*tau/10;
    ball(cap,m.gold,.348*sin(a),.041,.353*cos(a),.033,.034,.033,9);
  }
  ball(elbow,m.shade,0,0,0,.209,.194,.184);
  ball(elbow,m.brass,d*.18,0,0,.063,.119,.126);
  shell(elbow,m.steel,[[-.481,.176,.169],[-.381,.181,.179],[-.166,.241,.236],[-.082,.212,.205]],24);
  rim(elbow,m.gold,-.176,.241,.239,.022);
  rim(elbow,m.shade,-.404,.18,.178,.03);
  rim(elbow,m.brass,-.473,.183,.173,.017);
  if(d<0){
    block(hand,m.glove,-.004,-.106,.004,.299,.311,.287,.082);
    for(let i=0;i<4;i++){
      const y=-.059-.072*i;
      const finger=bone(hand,'finger-1.'+i,-.138,y,.053);
      block(finger,m.glove,.016,0,.053,.146,.07,.174,.029);
      block(finger,m.silver,.021,0,.09,.132,.056,.107,.021);
      block(finger,m.leather,.112,0,.161,.144,.067,.079,.028);
      block(finger,m.shade,.096,0,.188,.101,.053,.042,.019);
      if(!m.tech)ball(finger,m.brass,-.043,0,.088,.015,.015,.015,6);
    }
    bar(hand,m.leather,[.131,-.075,.044],[.057,-.199,.207],.064,.058);
    ball(hand,m.steel,.073,-.161,.173,.072,.103,.067);
    (m.plasmaSword||sword)(hand,m);
    return {shoulder,elbow,hand};
  }
  ball(hand,m.glove,0,-.125,.004,.166,.196,.181);
  const knuckles=[];
  for(let i=0;i<4;i++){
    const z=.133-.083*i,y=-.136+.023*Math.abs(i-1.5);
    const finger=bone(hand,'finger'+d+'.'+i,d*.116,y,z);
    knuckles.push(finger);
    const r=.049-.002*Math.abs(i-1);
    bar(finger,m.glove,[0,0,0],[-d*.021,-.137,0],r,r*.94,10);
    bar(finger,m.leather,[-d*.021,-.137,0],[-d*.143,-.164,0],r*.937,r*.743,10);
    ball(finger,m.silver,0,0,0,.062,.077,.046,10);
    ball(finger,m.steel,-d*.026,-.112,0,.048,.057,.041,10);
  }
  bar(hand,m.leather,[-d*.116,-.052,.053],[-d*.147,-.173,.169],.068,.066);
  ball(hand,m.shade,-d*.144,-.148,.151,.062,.083,.075);
  return {shoulder,elbow,hand,knuckles};
}

function sword(hand,m){
  const h=bone(hand,'blade',0,-.172,.099);
  bar(h,m.glove,[0,-.389,0],[0,.366,0],.058,.058);
  for(let i=-5;i<=5;i++)rim(h,i%2?m.brass:m.leather,i*.058,.057,.054,.01,0,0,12);
  ball(h,m.gold,0,-.402,0,.102,.146,.102,12);
  ball(h,m.teal,0,-.409,.071,.07,.09,.054,10);
  const guard=group(h,0,.328,0);
  for(const d of both){
    bar(guard,m.gold,[0,0,0],[d*.357,.071,0],.098,.041,8);
    ball(guard,m.brass,d*.357,.071,0,.063,.059,.048,10);
  }
  star(guard,m.gold,0,0,.078,.158);
  ball(guard,m.teal,0,0,.102,.058,.068,.043);
  for(const d of both){
    const side=group(guard);
    side.rotation.y=d<0?PI:0;
    plate(side,m.steel,-.017,[[-.127,.093],[-.107,1.169],[0,1.612],[.107,1.169],[.127,.093]],.031,.011);
    plate(side,m.silver,.04,[[0,.131],[.106,.157],[.085,1.159],[0,1.536]],.008,.002);
    plate(side,m.shade,.058,[[-.026,.154],[.026,.154],[0,1.257]],.009,.002);
    for(let i=0;i<3;i++)star(side,m.gold,0,.243+.118*i,.073,.045);
  }
}

function guardShield(hand,m){
  const grip=group(hand,0,-.18,.046);
  bar(grip,m.leather,[0,0,-.269],[0,0,.268],.059,.058);
  for(const d of both)bar(grip,m.brass,[0,0,d*.214],[0,.173,d*.214],.046);
  const shield=group(grip,.126,.138,.246);
  const contour=[[-.692,.469],[-.47,.579],[0,.806],[.47,.579],[.692,.469],[.618,-.216],[.433,-.529],[0,-.93],[-.433,-.529],[-.618,-.216]];
  for(const [metal,r,z,depth] of [[m.glove,1,-.078,.109],[m.gold,1,.031,.053],[m.dark,.916,.094,.018],[m.teal,.845,.119,.026]]){
    const o=plate(shield,metal,z,contour.map(([x,y])=>[x*r,y*r]),depth,.013);
    const pos=o.geometry.attributes.position;
    for(let i=0;i<pos.count;i++)pos.setZ(i,pos.getZ(i)-.233*pos.getX(i)**2);
    o.geometry.computeVertexNormals();
  }
  for(let i=0;i<contour.length;i++){
    const [x,y]=contour[i],next=contour[(i+1)%contour.length];
    for(let k=0;k<3;k++){
      const X=.955*(x+(next[0]-x)*k/3),Y=.955*(y+(next[1]-y)*k/3);
      ball(shield,m.brass,X,Y,.103-.233*X*X,.022,.022,.022,8);
    }
  }
  for(const d of both)for(let i=0;i<3;i++){
    const g=group(shield,d*(.338+.057*i),-.225+i*.2,.131);
    g.rotation.y=d*.18;g.rotation.z=-d*.596;
    plate(g,m.gold,0,[[-.06,-.104],[.002,.142],[.063,-.039],[0,-.161]],.012,.005);
  }
  for(const [metal,r,z] of [[m.brass,.322,.155],[m.dark,.284,.169],[m.gold,.245,.183]])
    bar(shield,metal,[0,0,z],[0,0,z+.027],r,r,32);
  star(shield,m.silver,0,0,.216,.477);
  star(shield,m.gold,0,0,.241,.328);
  ball(shield,m.teal,0,0,.291,.133,.133,.072);
  ball(shield,m.gem,0,.009,.331,.088,.088,.051,20);
  return shield;
}

function cloth(t,m,p){
  const end=bone(t,'cape',0,-.127,-.432);
  for(const [lo,hi,mat] of [[0,.024,m.wine],[.024,.043,m.gold],[.043,1,m.red]]){
    const cape=surface(t,mat,m.compact?22:48,lo===.043?(m.compact?8:17):1,(u,v)=>{
      const x=2*u-1,h=1-(lo+(hi-lo)*v);
      return [x*(.484+.764*h)-.204*h*h,.823-2.024*h+.217*x*x*h,
        -.293-.597*h+.166*x*x-.169*sin(PI*h)+(.053+h*.059)*sin(5.174*PI*x)];
    });
    blend(cape,end,(_,v)=>(1-lo-(hi-lo)*v)**1.627);
  }
  const flap=surface(p,m.blue,m.compact?9:18,m.compact?6:14,(u,v)=>{
    const x=u*2-1;
    return [.244*x*(1.123-.194*v),-.649+v*.882+Math.abs(x)*.109*(1-v),.501-.077*v+.038*cos(x*6)];
  });
  blend(flap,end,(_,v)=>.356*(1-v));
}

export function knight(m){
  const root=group(),hips=bone(root,'pelvis',0,1.406,0);
  const chest=bone(hips,'spine',0,.32,0),head=bone(chest,'head',0,1.421,0);
  for(const d of both){
    leg(hips,m,d);
    const {hand}=arm(chest,m,d);
    if(d>0)(m.energyShield||guardShield)(hand,m);
  }
  torso(chest,m);belt(hips,m);
  if(m.tech)m.visor(head,m);
  else {helmet(head,m);plume(head,m);}
  cloth(chest,m,hips);
  const object=weld(root),bones=Object.fromEntries(object.skeleton.bones.map(b=>[b.name,b]));
  return {root,bones,object};
}

function watch(b,state,m){
  const {t,sway,breath,action:a,follow:f,tap,direction:d,choice}=m;
  const wait=state==='waiting',work=state==='working',sleep=state==='asleep';
  const look=work?.481*d*a:wait?.412*d*a:sleep?0:.634*d*a;
  const hips=b.pelvis,chest=b.spine;
  hips.position.set(.081*sway+(work?.188*d*f:0),sleep?.706:work?1.149-.078*f:1.292,0);
  hips.rotation.y=wait?0:-.133+.079*sway;
  chest.rotation.set(sleep?.598+.069*breath:work?.203+.069*f:wait?-.141:-.046,
    work?.413*d*f:wait?0:.269+.113*sway,wait?-.116+.054*tap:work?-.14*d*f:-.039*sway);
  chest.scale.y+=.042*breath;
  b.head.rotation.set(sleep?.443:work?-.144+.073*a:wait?-.144+.121*tap:.091*sway,look,
    sleep?.196:wait?.147:choice===2?.233*f:.041*sway);
  b.cape.rotation.set(.119+.087*breath+.273*f,.296*sway+.114*a,.147*sway);
  b.plume.rotation.set(-.052+.091*breath+.121*f,-.199*look,.107*sway);
  b.plumeTip.rotation.set(.196*sin(t*2.43-.82)+.317*f,-.286*look,.134*sin(t*1.67-.62));
  for(const s of both){
    const raised=work&&s===d;
    const foot=V(s*(work?.627:.464),.185+(raised?.207*tap:0),sleep?.327:s*.114);
    foot.sub(hips.position).applyQuaternion(hips.quaternion.clone().invert());
    grasp(b['hip'+s],b['knee'+s],b['foot'+s],foot,V(.338*s,.036,1),
      raised?.193*tap:0,s*.312-hips.rotation.y,0);
    b['cap'+s].rotation.z=s*(wait&&s===-1?.863:.228+.069*breath);
    b['eye'+s].position.x+=.034*d*a;
    b['orb'+s].scale.y=sleep?.018:1-.872*Math.max(0,cos(1.721*t+1.342))**112;
    b['brow'+s].rotation.set(0,s*.334,s*(work?.36:wait?.219:.114+.077*a));
    b['lid'+s].rotation.y=s*.332;
  }
  const arm=b['shoulder-1'],fore=b['elbow-1'],hand=b['hand-1'];
  if(wait){
    b.blade.scale.setScalar(.0001);
    signal(arm,fore,hand,m,1.657);
    fore.scale.y=1.238;
    fore.rotation.z+=.198;
    for(let i=0;i<4;i++)b['finger-1.'+i].rotation.z=-.819;
  }else if(sleep){
    b.blade.scale.setScalar(.0001);
    grasp(arm,fore,hand,V(-.475,.066,.832),V(-1,0,0),.445,0,-.12);
  }else{
    const goal=work?V(-1.014-.263*a,.352+.215*f,.715):V(-1.023+.084*sway,-.113,.414);
    grasp(arm,fore,hand,goal,V(-1,-.724,-.337),work?-.097-.349*a:0,-.437,
      work?.353+.288*f:2.327+.063*sway);
  }
  const shield=work?V(.342-.133*f,.522+.126*a,.863):sleep?V(.482,.468,.761):V(1.134,-.116,.454);
  grasp(b.shoulder1,b.elbow1,b.hand1,shield,V(.97,-.921,-.48),sleep?-.822:-.11,
    -.246+.128*f,work?.216:wait?-.193:.044*sway);
}
export const security={height:4.517,create:knight,pose:watch};
export const teamGuard={...security,create:compact(m=>knight({...m,compact:true}))};
