import {V,PI,tau,sin,cos,both,group,bone,ball,block,bar,thread,rim,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function create(base){
  const m={...base,cyan:dye(base.steel,0x62c5ea),white:dye(base.glove,0xf3f2df)};
  const root=group(),wheel=bone(root,'wheel',0,.513,0);
  const fork=bone(root,'fork',0,0,0);
  const tire=group(wheel);tire.rotation.z=PI/2;
  rim(tire,m.black,0,.368,.368,.13,0,0,36);
  for(let i=0;i<24;i++){
    const tread=group(tire);tread.rotation.y=i*tau/24;
    block(tread,m.dark,0,0,.489,.067,.212,.044).rotation.z=.283;
  }
  for(const s of both){
    rim(tire,m.cyan,s*.131,.353,.353,.043);
    rim(tire,m.silver,s*.123,.268,.268,.021);
    for(let i=0;i<5;i++){
      const spoke=group(tire);spoke.rotation.y=i*tau/5;
      bar(spoke,m.steel,[0,s*.079,.071],[0,s*.117,.333],.035,.058,8);
    }
    ball(tire,m.gold,0,s*.169,0,.123,.076,.123);
    thread(fork,m.shade,[[s*.18,.517,0],[s*.196,.824,0],[s*.119,1.084,0]],.074);
  }
  const body=bone(root,'body',0,1.407,0),head=bone(body,'head',0,.864,.035);
  bar(body,m.dark,[0,-.561,0],[0,.576,0],.149,.188);
  block(body,m.cyan,0,.008,0,1.033,.804,.829,.186);
  block(body,m.white,0,.003,.353,.824,.619,.235,.108);
  const face=group(body,0,.047,.474);face.rotation.x=PI/2;
  rim(face,m.dark,0,.193,.193,.037,0,0,18);
  ball(face,m.teal,0,0,0,.179,.063,.179);
  ball(face,m.gem,0,.046,0,.095,.051,.095,12);
  block(head,m.white,0,.069,0,1.793,1.242,1.176,.277);
  block(head,m.shade,0,.072,.461,1.622,1.039,.406,.174);
  block(head,m.black,0,.072,.527,1.499,.937,.364,.139);
  block(head,m.cyan,0,.651,0,.826,.153,.607,.069);
  const aerial=bone(head,'aerial',.283,.642,-.128);
  bar(aerial,m.shade,[0,0,0],[.086,.486,-.076],.053,.025);
  ball(aerial,m.gold,.086,.486,-.076,.106);
  ball(aerial,m.gem,.087,.501,-.013,.068,.068,.049,12);
  for(const s of both){
    const eye=bone(head,'eye'+s,s*.313,.107,.707);
    block(eye,m.gem,0,0,0,.174,.351,.061,.029);
    block(eye,m.eye,-.039,.082,.032,.051,.101,.017);
    for(let j=0;j<3;j++)block(head,m.glow,s*(.419+j*.054),-.141,.713,.022,.057,.012).rotation.z=-.302;
    const ear=group(head,s*.864,.107,0);ear.rotation.z=s*PI/2;
    bar(ear,m.dark,[0,-.143,0],[0,.024,0],.309,.33,22);
    rim(ear,m.cyan,-.142,.279,.279,.049,0,0,24);
    ball(ear,m.steel,0,-.143,0,.241,.068,.241);
    ball(ear,m.gold,0,-.21,0,.116,.034,.116,12);
    const arm=bone(body,'arm'+s,s*.556,.161,.023),fore=bone(arm,'fore'+s,0,-.633,0);
    const hand=bone(fore,'hand'+s,0,-.569,0);
    ball(arm,m.dark,0,0,0,.216);
    block(arm,m.cyan,0,-.237,0,.363,.532,.467,.127);
    block(arm,m.white,0,-.162,.231,.201,.05,.023);
    for(const i of both)bar(arm,m.steel,[.086*i,-.324,0],[.086*i,-.649,0],.054);
    ball(fore,m.shade,0,0,0,.184);
    bar(fore,m.white,[0,-.046,0],[0,-.483,0],.173,.224,18);
    rim(fore,m.cyan,-.41,.213,.213,.04,0,0,18);
    ball(hand,m.black,0,-.042,0,.212,.203,.161);
    for(let j=-1;j<=1;j++){
      const digit=bone(hand,'finger'+s+j,.124*j,-.15,0);
      block(digit,m.shade,0,-.118,.032,.107,.239,.164,.046);
      block(digit,m.cyan,0,-.244,.055,.109,.106,.133,.036);
    }
    ball(hand,m.dark,-s*.184,-.057,.051,.086,.156,.109,12).rotation.z=-s*.603;
  }
  const gear=bone(body,'gear',0,.125,1.076);
  const ring=group(gear);ring.rotation.x=PI/2;
  rim(ring,m.brass,0,.411,.411,.093);
  rim(ring,m.gold,.083,.408,.408,.026);
  rim(ring,m.shade,0,.139,.139,.053,0,0,18);
  for(let i=0;i<12;i++){
    const tooth=group(ring);tooth.rotation.y=tau*i/12;
    block(tooth,m.gold,0,0,.526,.157,.198,.159,.027);
    if(i%2)bar(tooth,m.brass,[0,0,.166],[0,0,.385],.063,.081,8);
  }
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y+=.044*breath-(sleep?.376:work?.101:0);
  b.body.rotation.set(sleep?.272:work?.233+.113*a:wait?-.066:0,work?.212*d*f:.119*sway,wait?-.132:.083*sway);
  b.head.rotation.set(sleep?.526:work?.233+.169*f:wait?-.189:0,work?.157*d*a:wait?.427*d*a:.738*d*f,sleep?.289:work?-.188:wait?.147:.129*sway);
  b.aerial.rotation.z=sleep?-1.124:wait?.337*tap:.263*breath;
  b.wheel.rotation.x=work?-.628*a:wait?.182*tap:.12*breath;
  for(const s of both){
    b['eye'+s].scale.y=sleep?.064:1-.916*Math.max(0,cos(1.59*t+1.3))**108;
    b['eye'+s].rotation.z=s*(work?.369:wait?.172:0);
    for(let j=-1;j<=1;j++){
      const finger=b['finger'+s+j];
      finger.rotation.z=wait&&s<0?j*.317:0;
      finger.rotation.x=wait&&s<0?0:-.661;
    }
    if(wait&&s<0){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.65);
      b['arm-1'].rotation.z+=.274;
      b['fore-1'].scale.y=1.231;
    }else if(work||sleep){
      const angle=.547*a-.16;
      const target=work?V(s*.599*cos(angle),.183+s*.599*sin(angle),1.066):V(.157*s,-.116,.616);
      grasp(b['arm'+s],b['fore'+s],b['hand'+s],target,V(s,-.176,.221),0,0,-s*(work?.364:1.188));
    }else b['arm'+s].rotation.z=s*(.729+.133*breath);
  }
  if(work)b.gear.rotation.z=.547*a-.16;
  else b.gear.scale.setScalar(.0001);
}
export const crew={height:3.754,create,pose};
