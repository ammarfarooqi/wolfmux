import { bake, ball, group, rock, stick, TAU } from './forms.js';
import { eye, ink, milk, sides, sweep } from './sculpt.js';
import { clamp, skipped, smooth } from './moves.js';

const blue=0x1a437d,aqua=0x308ebe,foam=0xc1ffff,belly=0xa4e1e6;
const {sin,cos,PI}=Math;

function humpback(p) {
  const body=group(p),tail=group(body,-1.49,.142,0);
  const fluke=group(tail,-2.63,.068,0);
  ball(body,blue,.675,.252,0,2.994,1.237,1.362,22);
  ball(body,belly,.947,-.213,0,2.721,.949,1.283,22);
  sweep(body,blue,[[-.631,1.134,0,.254],[-.953,1.677,0,.149],[-1.318,1.791,0,.011]]);
  sweep(tail,blue,[[0,0,0,.954],[-1.223,-.125,0,.636],[-2.096,-.091,0,.372],[-2.718,.101,0,.246]],18,12);
  const fins=[];
  for(const s of sides) {
    const fin=group(body,.134,-.155,s*1.047);
    sweep(fin,aqua,[[0,0,0,.439],[-.481,-.183,s*.682,.42],[-1.407,-.294,s*1.381,.257],[-2.202,-.171,s*1.611,.016]],14).scale.y=.495;
    fins.push(fin);
    const blade=group(fluke);
    sweep(blade,blue,[[0,0,0,.281],[-.14,.061,s*.566,.608],[-.392,.113,s*1.37,.435],[-1.114,.267,s*2.119,.019]],15).scale.y=.451;
    for(let k=0;k<5;k++) {
      const x=-1.497+k*.493;
      ball(body,aqua,x,.912+.191*sin(k*.77),s*(.636+.068*k),.174,.09,.122,8);
    }
    const face=group(body,2.276,.186,s*1.064,s*.677);
    eye(face,0,0,0,.144);
    ball(body,foam,2.025,.156,s*1.213,.059);
    sweep(body,ink,[[2.4,-.146,s*1.113,.037],[2.96,-.394,s*.902,.049],
      [3.48,-.42,s*.451,.046],[3.623,-.364,0,.041]]);
    for(let k=0;k<4;k++) {
      const x=1.693+.271*k;
      sweep(body,aqua,[[x,-.491,s*(1.163-k*.061),.021],[x-.36,-.967,s*(.762-k*.024),.024],
        [x-.718,-1.141,s*.139,.013]],8,5);
    }
  }
  return {body,fins,tail,fluke};
}

function splash(parent,bright) {
  const foamRing=group(parent);
  for(let k=0;k<22;k++){
    const g=group(foamRing,0,0,0,k*TAU/22);
    ball(g,k%3?foam:0x86eafe,0,.051,1.109,.136+.028*(k%3),.092,.042+.016*(k%4),8);
    if(k%2)ball(g,foam,.173,.147,1.279,.062,.063,.027,7);
  }
  bake(foamRing,bright).castShadow=false;
  const plumes=group(parent),spray=[];
  for(let i=0;i<23;i++) {
    const g=group(plumes,0,0,0,i*2.4);
    const r=1.251+.417*(i%4);
    const h=.811+.32*(i%5);
    sweep(g,i%2?foam:0x58dfff,[[0,0,.702,.209],[0,h*.71,r*.688,.129],[0,h,r,.004]],7,5);
    ball(g,foam,0,h+.34,r+.153,.081,.146,.077,7);
    spray.push(g);
  }
  bake(plumes,bright,spray).castShadow=false;
  return p=>{
    const t=clamp(p);
    foamRing.visible=plumes.visible=t>0 && t<1;
    if(!foamRing.visible)return;
    const height=sin(PI*t);
    foamRing.position.y=(height-1)*.157;
    foamRing.scale.set(1.266+3.671*t,height,1.3+2.251*t);
    plumes.scale.set(.35+t,height,.35+t);
    for(let i=0;i<spray.length;i++)spray[i].rotation.x=-.143+.517*t+.026*(i%3);
  };
}

export function whale(parent,material,bright,clock,still) {
  const sea=group(parent),pod=group(sea),swim=group(pod);
  const figure=group(swim);
  const {body,fins,tail,fluke}=humpback(figure);
  const mesh=bake(figure,material,[body,...fins,tail,fluke]);
  mesh.castShadow=false;
  const spray=splash(pod,bright);
  const spout=group(pod);
  for(let i=0;i<8;i++){
    const plume=group(spout,0,0,0,i*TAU/8);
    sweep(plume,foam,[[0,0,0,.071],[0,1.081,.132,.068],[0,1.423,.473,.046],[0,1.262,.773,.003]],8,6);
    rock(plume,foam,0,1.013,.91,.052,.103,.052);
  }
  bake(spout,bright).castShadow=false;
  let swimTime=0,baseX=0,baseZ=0,last=0,dance=null;
  const motion={t:0,dance:0};
  function layout(list) {
    const small=list.length<=2;
    sea.visible=list.length>0;
    baseX=small?(list.length===1?9.6:15.84):29.214;
    baseZ=small?(list.length===1?7.1:14.916):20.394;
    pod.scale.setScalar(small?.71:1.085);
  }
  function pose(t) {
    const a=swimTime*.139;
    const p=dance??0;
    Object.assign(motion,{t,dance:p});
    // Smooth the takeoff, bank through a ballistic arc and kick the tail
    // on entry. The waterline clips the body naturally as it dives.
    const arc=clamp((p-.102)/.753),height=4*arc*(1-arc);
    const roll=-TAU*smooth((p-.304)/.5);
    const bob=.133*sin(1.79*t);
    pod.position.set(baseX+2.241*sin(a),-1.62,baseZ+3.65*cos(a));
    pod.rotation.y=Math.atan2(3.65*sin(a),2.241*cos(a));
    swim.position.set(2.306*(arc-.5)*height,-.772+bob+height*5.456-.775*sin(p*PI*3),0);
    swim.rotation.z=.052*cos(t*1.61)+1.119*sin(arc*TAU)*Math.sqrt(height);
    body.rotation.x=roll;
    tail.rotation.z=.201*sin(t*2.216)+height*.527;
    fluke.rotation.z=.292*sin(t*2.216-1.271)-height*.75;
    for(let i=0;i<fins.length;i++)fins[i].rotation.x=(i?1:-1)*(.258*sin(t*2.717)+height*.887);
    const blow=dance===null && !still()?Math.max(0,cos(t*.745))**14:0;
    spout.visible=blow>.046;
    spout.position.set(1.115,.698+bob,0);
    spout.scale.setScalar(.02+blow);
    spray(p<.53?(p-.066)/.457:(p-.653)/.347);
  }
  return {layout,pickMesh:mesh,figure,anchor:swim,motion,
    animate(t,delta){
      last=t;
      if(still())swimTime=0;
      else if(dance===null)swimTime+=delta;
      pose(t);
    },
    whaleDance(){
      if(still()||!sea.visible)return skipped();
      return clock.start(2.8,p=>{dance=p;pose(last);},()=>{dance=null;pose(last);});
    }
  };
}
