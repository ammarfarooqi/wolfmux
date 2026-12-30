import * as T from '../../vendor/three.module.min.js';
import { bake, ball, box, drum, group, hoop, stick, TAU } from './forms.js';

const cream=0xfffae7, ink=0x1c3049, gold=0xffb332, scarlet=0xf35934, mint=0x18cfa5;
const colors={blocked:scarlet,'merge ask':0x9855e8,question:0x1b89eb,answer:mint,report:0x418fe4,done:mint};
const {sin,cos,PI}=Math;
const clamp=t=>Math.min(1,Math.max(0,t));
const ease=t=>t*t*(3-2*t);
const kinds=new Set(['message','task_assigned','task_delivered']);
const moments=new Set(['task_claimed','task_accepted','task_reopened','task_blocked','task_unblocked','agent_rotated']);

function line(p,c,x,y,u,v,r=.043,z=.158) {
  stick(p,c,[x,y,z],[u,v,z],r,r,7);
}
function check(p,c,r=.065,z=.158) {
  line(p,c,-.297,.02,-.088,-.19,r,z);
  line(p,c,-.103,-.19,.298,.219,r,z);
}
function turn(p,c,reverse) {
  const g=group(p);
  if(reverse)g.rotation.z=PI;
  const arc=t=>[.38*cos(t),.38*sin(t)];
  for(let i=0;i<9;i++)line(g,c,...arc(.186+i*.253),...arc(.439+i*.253),.058);
  line(g,c,-.31,.245,-.298,.505,.051);
  line(g,c,-.31,.245,-.079,.266,.051);
}
function bang(p,c,z) {
  box(p,c,0,.108,z,.125,.336,.036);
  ball(p,c,0,-.175,z,.076,.076,.032);
}
function emblem(p,kind) {
  const tone={task_claimed:0x4898eb,task_accepted:mint,task_blocked:scarlet,
    task_unblocked:mint,task_reopened:gold,agent_rotated:0x9754eb}[kind];
  const n=kind==='task_blocked'?8:24;
  drum(p,ink,0,0,0,.678,.15,.678,n).rotation.x=PI/2;
  drum(p,tone,0,0,.073,.603,.104,.603,n).rotation.x=PI/2;
  switch(kind) {
    case 'task_claimed':
      box(p,cream,0,0,.15,.58,.696,.047);
      box(p,ink,0,.348,.179,.315,.123,.038);
      check(p,ink,.053,.191);
      break;
    case 'task_accepted':
      for(let i=0;i<5;i++) {
        const ray=group(p);ray.rotation.z=i*TAU/5;
        drum(ray,gold,0,.299,.154,.178,.372,0,5);
      }
      ball(p,gold,0,0,.151,.283,.283,.049);
      check(p,ink,.061,.234);
      break;
    case 'task_reopened':
      turn(p,ink,false);
      line(p,ink,.377,.107,.377,-.218,.057);
      break;
    case 'task_blocked':
      bang(p,cream,.159);
      break;
    case 'task_unblocked':
      box(p,ink,0,-.133,.172,.575,.404,.076);
      ball(p,cream,0,-.128,.221,.059,.087,.025);
      line(p,cream,-.186,.035,-.186,.303,.047);
      line(p,cream,-.186,.303,.186,.393,.047);
      line(p,cream,.186,.393,.186,.228,.047);
      break;
    case 'agent_rotated':
      turn(p,cream,false);
      turn(p,cream,true);
      break;
  }
}
function packageArt(p,event) {
  if(event.kind==='task_delivered') {
    box(p,ink,0,0,0,1.221,1.15,.171);
    box(p,cream,0,0,.084,1.136,1.101,.083);
    for(const y of [-.525,.525])stick(p,gold,[-.683,y,.09],[.683,y,.09],.083);
    check(p,mint,.09,.175);
  } else if(event.kind==='task_assigned') {
    box(p,ink,0,0,0,1.637,1.164,.202,.076);
    box(p,gold,0,0,.062,1.512,1.054,.205,.079);
    box(p,cream,0,0,.171,.179,1.035,.04);
    box(p,cream,0,0,.176,1.505,.157,.04);
  } else {
    const tint=colors[event.what]||scarlet;
    box(p,ink,0,0,0,1.658,1.166,.217,.083);
    box(p,cream,0,0,.064,1.544,1.028,.203,.085);
    for(const s of [-1,1])line(p,tint,s*.729,.437,0,-.117,.049,.174);
    ball(p,tint,0,-.092,.178,.191,.191,.054);
    const seal=group(p,0,-.092,.238);
    seal.scale.setScalar(.445);
    if(event.what==='blocked')bang(seal,cream,0);
    else if(event.what==='merge ask') {
      line(seal,cream,-.147,-.264,-.147,.243,.05,0);
      line(seal,cream,-.147,-.049,.201,.155,.05,0);
      ball(seal,cream,.204,.164,0,.095);
    } else if(event.what==='answer'||event.what==='done')check(seal,cream,.074,0);
  }
}

// The courier and all of its feedback share a single simulation clock.
// Cancellation, tab hiding and reduced motion never rely on a wall timer.
export function postOffice(root,lookup,view) {
  const active=new Set();
  const paper=new T.MeshBasicMaterial({vertexColors:true});
  const thread=new T.MeshBasicMaterial({vertexColors:true,transparent:true,opacity:.94,depthWrite:false});
  function schedule(layer,object,duration,draw,labelAnchor) {
    let resolve;
    const done=new Promise(f=>resolve=f);
    const run={elapsed:0,duration,draw,cancel(){
      if(!active.delete(run))return;
      layer.removeFromParent();
      layer.traverse(o=>o.geometry?.dispose());
      resolve();
    }};
    active.add(run);
    draw(0);
    return {object,labelAnchor,done,cancel:run.cancel,isLetter:!!labelAnchor};
  }
  function moment(kind,agent) {
    const object=group(root);
    const sign=group(object);
    emblem(sign,kind);
    bake(sign,paper).castShadow=false;
    const sparks=group(object);
    for(let i=0;i<8;i++){
      const r=group(sparks);r.rotation.z=i*TAU/8;
      box(r,i%2?gold:cream,0,.883,0,.073,.235,.063);
    }
    bake(sparks,paper).castShadow=false;
    const rotate=kind==='agent_rotated';
    return schedule(object,object,rotate?2.2:1.86,t=>{
      const scale=view()==='machine'?1.72:.76;
      const pulse=sin(PI*clamp(t*2));
      object.position.copy(agent.labelAnchor.position);
      object.position.y+=scale*(.741+.248*pulse+.35*sin(t*PI));
      object.rotation.x=-.55;
      object.scale.setScalar(scale*Math.max(.001,Math.min(1,t*6,(1-t)*5)));
      sparks.visible=t<.466;
      sparks.scale.setScalar(.611+2.05*t);
      sign.rotation.z=rotate ? -TAU*ease(t) : sin(t*TAU)*.104;
      agent.gesture?.(t,kind);
    });
  }
  function letter(event,sender,receiver) {
    const a=(sender||receiver).labelAnchor.position.clone();
    const b=(receiver||sender).labelAnchor.position.clone();
    const distance=a.distanceTo(b);
    const across=distance>10;
    // A system notice with no sender arrives vertically over its recipient.
    if(!sender)a.y+=3.15;
    else if(!receiver)b.y+=3.15;
    else if(distance<.01){a.x-=.706;b.x+=.706;}
    const mid=a.clone().lerp(b,.5);
    mid.y+=across?Math.min(16,distance*.537):Math.max(3.081,distance*.593);
    const path=new T.QuadraticBezierCurve3(a,mid,b);
    const layer=group(root),object=group(layer),labelAnchor=group(object);
    const carrier=group(object), body=group(carrier);
    carrier.rotation.x=-.567;
    packageArt(body,event);
    bake(body,paper).castShadow=false;
    const wings=[-1,1].map(side=>{
      const wing=group(carrier,.732*side,.015,0);
      for(let k=0;k<3;k++) {
        const f=ball(wing,k===0?gold:cream,side*(.389-.095*k),.403-k*.229,0,.562-k*.11,.149,.093);
        f.rotation.z=side*.434;
      }
      bake(wing,paper).castShadow=false;
      return wing;
    });
    const trail=group(layer);
    const n=Math.max(7,Math.floor(distance*(across?1.063:1.992)));
    const radius=across?.093:.053;
    for(let i=0;i<n;i++){
      const p=path.getPoint(i/n),q=path.getPoint((i+.563)/n);
      stick(trail,i%3?cream:gold,p.toArray(),q.toArray(),radius);
    }
    for(const pt of [a,b])ball(trail,gold,pt.x,pt.y,pt.z,radius*2.5);
    const stitches=bake(trail,thread);
    stitches.castShadow=false;
    stitches.renderOrder=3;
    const duration=across?4.21:2.927;
    return schedule(layer,object,duration,t=>{
      const scale=view()==='machine'?(across?1.424:.903):.463;
      const u=clamp((t-.088)/.799);
      const pathT=.661*u+.339*ease(u);
      path.getPoint(pathT,object.position);
      const size=scale*Math.max(.001,Math.min(1,t*8.5,(1-t)*9.25));
      labelAnchor.position.y=.857*size;
      carrier.scale.setScalar(size);
      carrier.rotation.z=(b.x>a.x?1:-1)*(.5-u)*.59;
      const beat=.438*sin(t*duration*TAU*1.903);
      wings[0].rotation.z=-beat;
      wings[1].rotation.z=beat;
      sender?.gesture?.(clamp(t/.247),'send');
      receiver?.gesture?.(clamp((t-.727)/.273),event.kind==='task_delivered'?'receiveReport':'receive');
    },labelAnchor);
  }
  const skipped=()=>({done:Promise.resolve(),isLetter:false,cancel(){}});
  function play(event,still) {
    if(still)return skipped();
    const sender=lookup(event.from), receiver=lookup(event.to);
    if(kinds.has(event.kind) && (sender||receiver))return letter(event,sender,receiver);
    if(moments.has(event.kind) && receiver)return moment(event.kind,receiver);
    return skipped();
  }
  function finish(){for(const f of active)f.cancel();}
  return {play,finish,update(delta){
    for(const f of active) {
      f.elapsed+=delta;
      f.draw(Math.min(1,f.elapsed/f.duration));
      if(f.elapsed>=f.duration)f.cancel();
    }
    return active.size>0;
  },dispose(){finish();paper.dispose();thread.dispose();}};
}
