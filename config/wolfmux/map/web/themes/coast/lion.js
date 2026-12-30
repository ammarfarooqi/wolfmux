import { bake, ball, box, drum, group, hoop, rock, stick, TAU } from './forms.js';
import { gold, ink, milk, sides, sweep, eye } from './sculpt.js';
import { clamp, skipped, smooth } from './moves.js';

const coat=0xffa91a,amber=0xe36d16,mane=0x96291c,rust=0xc83a11;
const {PI,sin,cos}=Math;
function cat(parent) {
  const body=group(parent,0,1.352,0);
  ball(body,coat,0,.005,-.179,.661,.697,1.562,14);
  ball(body,amber,0,.046,.678,.756,.806,.777,14);
  const tail=group(body,0,.191,-1.387);
  sweep(tail,amber,[[0,0,0,.146],[.086,-.071,-.998,.111],[-.188,.687,-1.816,.093],[-.163,1.271,-1.673,.093]]);
  rock(tail,mane,-.16,1.407,-1.63,.233,.368,.219);
  for(const s of sides)for(const k of sides) {
    const leg=group(parent,s*(k===1?.498:.423),0,k*1.034);
    ball(leg,coat,0,1.018,0,.342,.654,.421);
    stick(leg,k===1?coat:amber,[0,.287,.016],[0,1.107,0],.19,.274);
    ball(leg,milk,0,.194,.101,.286,.191,.394);
    for(let i=-1;i<=1;i++)ball(leg,milk,i*.143,.147,.318,.131,.132,.185);
  }
  const neck=group(body,0,.31,.712);
  const head=group(neck,0,.538,.499);
  for(let k=0;k<14;k++){
    const crest=group(head,0,0,-.173);
    crest.rotation.z=k*TAU/14;
    rock(crest,k%2?mane:rust,0,.706,0,.463,.659,.634);
    rock(crest,k%2?rust:amber,0,.649,.268,.318,.419,.386);
  }
  ball(head,coat,0,.041,.237,.766,.801,.626,16);
  for(const s of sides){
    ball(head,coat,s*.739,.671,.118,.276,.284,.183);
    ball(head,mane,s*.749,.659,.229,.191,.19,.121);
    eye(head,s*.309,.138,.79,.111);
    box(head,mane,s*.341,.312,.772,.399,.107,.107,.032).rotation.z=s*.217;
    ball(head,milk,s*.216,-.133,.857,.336,.274,.249);
    stick(head,milk,[s*.348,-.169,.913],[s*.344,-.502,.928],.081,.009);
    for(let i=0;i<3;i++)stick(head,milk,[s*.356,-.118-i*.074,1.017],[s*.864,-.08-i*.153,.942],.023,.013);
  }
  rock(head,ink,0,-.061,1.057,.213,.121,.116);
  const jaw=group(head,0,-.296,.429);
  ball(jaw,milk,0,-.079,.307,.398,.193,.426);
  ball(jaw,0xcb3f56,0,.037,.337,.281,.084,.324);
  ball(head,0x4a1825,0,-.332,.547,.347,.265,.135);
  return {body,tail,neck,head,jaw};
}

function roar(parent,bright){
  const voice=group(parent,0,-.374,1.27);
  const rings=[];
  for(let i=0;i<3;i++){
    const ring=group(voice);
    hoop(ring,i===1?gold:milk,0,0,0,1,.055,32);
    rings.push(ring);
  }
  const rays=group(voice);
  for(let i=0;i<8;i++){
    const ray=group(rays,0,0,0);
    ray.rotation.z=i*TAU/8;
    stick(ray,gold,[0,.729,1.363],[0,1.337,2.136],.061,.014);
  }
  const mesh=bake(voice,bright,[...rings,rays]);
  mesh.castShadow=false;
  mesh.boundingSphere.radius+=4;
  voice.visible=false;
  return p=>{
    voice.visible=p>0 && p<1;
    if(!voice.visible)return;
    for(let i=0;i<3;i++){
      const t=clamp((p-i*.145)/.707),r=.294+t*1.173;
      rings[i].position.z=t*3.363;
      rings[i].scale.set(r,r,Math.max(.004,sin(PI*t)));
      if(t===0||t===1)rings[i].scale.setScalar(.001);
    }
    rays.scale.setScalar(.001+sin(PI*p));
  };
}

export function lion(parent,material,bright,clock,still) {
  const ledge=group(parent),pride=group(ledge);
  drum(pride,0x505975,0,-.907,0,1.947,1.793,1.783,9);
  drum(pride,0x8fa07b,0,-.064,0,1.876,.284,1.758,9);
  drum(pride,0x6b9539,0,.065,0,1.802,.124,1.736,9);
  bake(pride,material);
  const king=group(ledge,0,.127,0,1.008);
  const figure=group(king);
  const {body,tail,neck,head,jaw}=cat(figure);
  const pickMesh=bake(figure,material,[body,tail,neck,head,jaw]);
  pickMesh.castShadow=false;
  const emitter=group(head),voice=roar(emitter,bright);
  const mouth={emitter,head,offset:[0,-.026,-.020]};
  let last=0,amount=0;
  const motion={t:0,roar:0};
  function layout(list) {
    const hub=list.find(v=>v.t.is_hub);
    ledge.visible=!!hub;
    if(!hub)return;
    ledge.position.set(hub.x+hub.rx*.941,0,hub.z+hub.rz*.264);
    ledge.scale.setScalar(Math.min(1.022,hub.rx*.163));
  }
  function animate(t) {
    last=t;
    Object.assign(motion,{t,roar:amount});
    body.scale.y=1+.026*sin(t*1.86)+amount*.087;
    tail.rotation.y=.473*sin(t*1.33)+amount*.43;
    neck.rotation.x=-.072-.423*amount;
    head.rotation.y=-.231+.159*cos(t*.81);
    head.rotation.x=.096*sin(t*.989)-amount*.199;
    jaw.rotation.x=amount*.969;
  }
  return {layout,animate,pickMesh,figure,anchor:king,motion,mouth,lionRoar(){
    if(still()||!ledge.visible)return skipped();
    return clock.start(2,p=>{
      amount=smooth(p/.259)*smooth((1-p)/.217);
      animate(last);
      voice(clamp((p-.18)/.76));
    },()=>{amount=0;voice(0);animate(last);});
  }};
}
