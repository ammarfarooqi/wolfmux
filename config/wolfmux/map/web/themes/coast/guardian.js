import * as T from '../../vendor/three.module.min.js';
import { clamp, smooth, skipped } from './moves.js';
import { bake, ball, box, drum, group, rock, stick } from './forms.js';
import { ink, milk, gold, sides, eye, plate, sweep } from './sculpt.js';

const scales=0x21649e, shade=0x152d61, coral=0xff4c35, sky=0x5bdfdf;
function wing(body,s) {
  const arm=group(body,s*.584,.641,-.277,-s*.26);
  const wrist=[s*1.637,2.717,-.171];
  const finger=[[s*3.681,1.184],[s*3.127,.129],[s*2.396,-.515],[s*1.594,-.777],[s*.412,-.548]];
  const elbow=[s*.628,1.036,0];
  for(let k=0;k<4;k++){
    const a=finger[k],b=finger[k+1],c=[(a[0]+b[0])*.469,(a[1]+b[1])*.5+.444];
    const w=[wrist[0],wrist[1]];
    plate(arm,k%2?coral:0xee3034,-.186,[w,a,c,b],.041);
    const p=[a[0],a[1],-.113];
    stick(arm,shade,wrist,p,.123,.047);
    const v=[p[0]+s*.054,p[1]-.176,p[2]];
    stick(arm,gold,p,v,.061,.003);
  }
  sweep(arm,shade,[[0,0,0,.272],[...elbow,.193],[...wrist,.146],[s*2.38,2.372,-.138,.091],[s*3.681,1.184,-.138,.019]]);
  ball(arm,scales,...wrist,.184);
  stick(arm,gold,wrist,[s*1.812,3.187,-.196],.131,.006);
  return arm;
}

export function guardian(parent) {
  const perch=group(parent);
  for(let i=0;i<7;i++) {
    const a=i*Math.PI*2/7;
    const ledge=group(perch,Math.sin(a)*1.432,-1.23,Math.cos(a)*1.173,a);
    drum(ledge,i%2?0x42627b:0x2a4968,0,0,0,.883,1.547+i*.118,.727,6);
    drum(ledge,0xa0b8b4,0,.769+i*.059,0,.769,.124,.667,6);
  }
  drum(perch,0x355473,0,-.691,0,1.711,1.488,1.642,9);
  drum(perch,0xb7c1b3,0,.021,0,1.694,.264,1.577,9);
  const body=group(perch,0,1.672,0);
  ball(body,scales,0,.075,0,1.112,1.327,.924,14);
  ball(body,gold,0,.074,.291,.881,1.288,.818,14);
  for(let i=0;i<5;i++) {
    const y=-.724+i*.322;
    const z=1.063-.261*y*y;
    sweep(body,0xdf7b29,[[-.629,y+.093,z-.229,.037],[0,y,z+.041,.044],[.629,y+.093,z-.229,.037]],8);
  }
  const tail=group(body,0,-.864,-.348);
  sweep(tail,scales,[[0,0,0,.472],[-1.271,-.187,-.562,.417],[-2.499,-.232,.053,.297],[-2.836,-.351,1.48,.212],
    [-1.978,-.552,2.433,.141],[-1.277,-.529,2.664,.071]],23);
  rock(tail,coral,-1.155,-.537,2.711,.419,.211,.129);
  const wings=[];
  for(const s of sides){
    wings.push(wing(body,s));
    ball(body,shade,s*.818,-.616,.038,.612,.824,.586);
    ball(body,scales,s*1.105,-1.278,.351,.532,.279,.671);
    stick(body,scales,[s*.677,.503,.279],[s*.568,-1.305,1.199],.286,.223);
    ball(body,shade,s*.563,-1.319,1.269,.337,.234,.416);
    for(let i=-1;i<=1;i++){
      stick(body,milk,[s*.558+i*.192,-1.322,1.491],[s*.567+i*.211,-1.481,1.836],.093,.004);
      stick(body,milk,[s*1.101+i*.234,-1.331,.814],[s*1.102+i*.254,-1.479,1.169],.099,.004);
    }
  }
  const neck=group(body,0,.774,0);
  sweep(neck,scales,[[0,0,0,.719],[.009,1.087,-.176,.595],[.33,2.277,.197,.511],[.344,2.547,.52,.543]]);
  sweep(neck,gold,[[0,0,.407,.476],[.021,1.059,.204,.342],[.328,2.201,.51,.287]]);
  const head=group(neck,.291,2.661,.332,.427);
  head.rotation.z=-.111;head.rotation.x=.107;
  ball(head,scales,0,0,0,.911,.719,.854,16);
  for(const s of sides){
    const horn=group(head,s*.478,.433,-.215);
    sweep(horn,milk,[[0,0,0,.211],[s*.211,.362,-.301,.122],[s*.396,.946,-.434,.009]]);
    plate(head,shade,-.157,[[s*.53,.193],[s*1.432,.467],[s*.94,-.156],[s*1.201,-.388],[s*.539,-.402]]);
    ball(head,sky,s*.612,-.189,.298,.396,.356,.351);
    ball(head,gold,s*.559,.029,.567,.269,.257,.18);
    eye(head,s*.52,.016,.709,.12);
    stick(head,shade,[s*.319,.129,.742],[s*.861,.349,.382],.105,.078);
  }
  for(let k=0;k<3;k++)rock(head,coral,0,.68-k*.055,.374-k*.408,.168,.341+k*.111,.256);
  box(head,ink,0,-.424,.831,1.142,.241,1.026,.093);
  box(head,scales,0,-.179,.986,1.26,.481,1.03,.161);
  const jaw=group(head,0,-.568,.367);
  box(jaw,gold,0,0,.477,1.09,.209,.954,.096);
  for(const s of sides){
    ball(head,shade,s*.326,-.066,1.478,.082,.119,.071);
    stick(head,milk,[s*.442,-.302,1.325],[s*.437,-.656,1.331],.092,.007);
  }
  return {perch,body,neck,head,wings,tail,jaw};
}

function flame(parent,material){
  const jet=group(parent,0,-.508,1.436);
  jet.rotation.x=.094;
  for(const [color,length,r] of [[0xff4612,5.61,.62],[0xffa30c,4.32,.69],[0xffef82,2.893,.54]]){
    const h=group(jet,0,0,0);
    sweep(h,color,[[0,0,0,.121],[0,.015,length*.35,r*.546],[0,.06,length*.681,r],
      [0,.123,length*.881,r*.568],[0,.301,length,.006]],12,9);
  }
  const flickers=[];
  for(let i=0;i<9;i++){
    const a=i*2.4,f=group(jet,0,0,1.652);
    const x=Math.sin(a),y=Math.cos(a);
    sweep(f,i%2?0xffac0a:0xff6016,[[0,0,0,.091],[x*.568,y*.573,1.244,.247],
      [x*.834,y*.773,2.146,.154],[x*1.131,y*.815+.427,2.783,.004]],9);
    rock(f,i%2?0xffed91:0xffa00e,x*1.157,y+.582,3.331,.089,.103,.247);
    flickers.push(f);
  }
  bake(jet,material,flickers).castShadow=false;
  jet.visible=false;
  return (power,t)=>{
    jet.visible=power>.003;
    if(!jet.visible)return;
    jet.scale.set(.6+.4*power,.6+.4*power,1.29*power);
    for(let i=0;i<flickers.length;i++) {
      flickers[i].scale.z=.878+.226*Math.sin(t*49+i*2.13);
      flickers[i].rotation.z=.207*Math.cos(t*26+i*.31);
    }
  };
}

export function dragon(parent,material,bright,clock,still) {
  const mount=group(parent),flying=group(parent);
  const {perch,body,head,neck,tail,wings,jaw}=guardian(mount);
  const figure=group(flying);
  figure.add(body);
  bake(perch,material);
  const pickMesh=bake(figure,material,[body,head,neck,tail,...wings,jaw]);
  pickMesh.castShadow=false;
  const emitter=group(head),burn=flame(emitter,bright);
  const mouth={emitter,head,offset:[0,.041,.224]};
  let home=null,target=null,sites=new Map(),current=null,at=0;
  let flight=0,breath=0;
  const motion={t:0,flight:0,breath:0,resting:true,modelYaw:0};
  const scale=.87;
  // Settle on the outer shore, opposite the tower. The jet points
  // out to sea, away from the table, warning marker and name below it.
  function shore(site){
    const side=site.idx%2?1:-1;
    return {point:new T.Vector3(site.x+side*(site.rx*.875+.368),.099,site.z-site.rz*.303),
      yaw:side*.732,size:scale};
  }
  function settle(dest) {
    current=dest;
    flying.visible=!!dest;
    if(!dest)return;
    flying.position.copy(dest.point);
    flying.rotation.set(0,dest.yaw,0);
    flying.scale.setScalar(dest.size);
  }
  function layout(list) {
    sites=new Map(list.map(v=>[v.t.id,shore(v)]));
    const hub=list.find(v=>v.t.is_hub);
    home=hub?{point:new T.Vector3(hub.x-hub.rx*.675-5.74,.032,hub.z+hub.rz*.484+1.278),yaw:.212,size:.692}:null;
    mount.visible=!!home;
    if(home){
      mount.position.copy(home.point);
      mount.scale.setScalar(home.size);
    }
    if(!sites.has(target))target=null;
    settle(sites.get(target)||home);
  }
  function animate(t) {
    at=t;
    const pulse=Math.sin(t*1.826);
    const resting=current===home && !flight;
    Object.assign(motion,{t,flight,breath,resting,modelYaw:flying.rotation.y});
    body.scale.y=1+.021*pulse;
    body.rotation.x=(resting?.152:0)+.171*flight;
    head.rotation.y=(resting?.427:flying.rotation.y*.641)+(1-breath)*.12*Math.sin(t*.714);
    head.rotation.x=.083-.112*breath;
    neck.rotation.x=(resting?.344:.019)+.034*pulse-.191*breath;
    jaw.rotation.x=.626*breath;
    tail.rotation.y=.144*Math.sin(t*1.369)+flight*.25;
    for(let i=0;i<2;i++) {
      const s=i?1:-1;
      wings[i].rotation.z=s*(.053*pulse+flight*.581*Math.sin(t*10.44));
      wings[i].rotation.y=-s*(resting?1.03:.26)+s*.217*breath;
    }
  }
  function travel(id,fire) {
    const dest=fire?sites.get(id):home;
    if(clock.busy)return skipped();
    if(!fire && target===null)return skipped(true);
    if(!dest){
      if(!fire){target=null;settle(null);}
      return skipped(!fire);
    }
    if(still()){
      target=id;
      settle(dest);animate(0);
      return skipped(!fire);
    }
    const origin=current;
    const fly=origin!==dest && !!origin;
    const duration=fly&&fire?3.6:1.8;
    const arc=fly?Math.min(8,3.9+origin.point.distanceTo(dest.point)*.129):0;
    flying.visible=true;
    return clock.start(duration,t=>{
      const moving=fly?clamp(t*(fire?2:1)):1;
      const ease=smooth(moving);
      flight=moving===1?0:Math.sin(moving*Math.PI);
      if(fly && moving<1){
        flying.position.lerpVectors(origin.point,dest.point,ease);
        flying.position.y+=arc*flight;
        flying.rotation.y=origin.yaw+(dest.yaw-origin.yaw)*ease;
        flying.scale.setScalar(origin.size+(dest.size-origin.size)*ease);
      } else settle(dest);
      const u=fire?(fly?clamp(t*2-1):t):0;
      const burst=(start,end)=>smooth((u-start)/.089)*smooth((end-u)/.093);
      const power=burst(.155,.488)+burst(.569,.958);
      breath=smooth(u*7)*smooth((1-u)*9);
      animate(at);
      burn(power,u);
    },finished=>{
      if(finished)target=id;
      flight=breath=0;
      burn(0,0);
      settle(finished?dest:origin);
      animate(at);
    });
  }
  return {layout,animate,pickMesh,figure,anchor:flying,motion,mouth,
    dragonFire:id=>travel(id,true),
    dragonRest:()=>travel(null,false)
  };
}
