import {T,PI,tau,sin,cos} from './forge.js';
import {rig} from './beast-rig.js';
import {dragonShape,lionShape} from './beast-shapes.js';
import {whaleShape} from './whale.js';

export {studio as environment} from './finish.js';

function pulse(parts,t,energy) {
  const swell=1+.064*sin(t*4.28)+.103*energy;
  for (const key of ['coreGlow','coreGlowLeft','coreGlowRight']) {
    parts[key]?.scale.multiplyScalar(swell);
  }
  // A slow glance lives on the visor pivots, separate from the head turn.
  const glance=.039*sin(t*.93);
  parts.eyeLeft.rotation.y+=glance;
  parts.eyeRight.rotation.y+=glance;
}

function dragon(parts,{t,breath,flight,resting,modelYaw,asleep,waiting}) {
  const swell=sin(t*1.826), head=parts.head;
  parts.body.scale.y*=1+.021*swell;
  if (resting || flight) parts.body.rotation.x=(resting?.152:0)+.171*flight;
  parts.neck.rotation.x=(resting?.344:0)+.034*swell-.191*breath-.162*waiting;
  head.rotation.x=.107-.112*breath+.25*asleep-.34*waiting;
  const facing=modelYaw===undefined || resting ? .427 : modelYaw*.641;
  head.rotation.y=facing+(1-breath)*.12*sin(t*.714)-.55*waiting;
  parts.jaw.rotation.x=.626*breath;
  parts.tail.rotation.y=.144*sin(t*1.369)+flight*.25;
  for (const [side,wing] of [[-1,parts.wingRight],[1,parts.wingLeft]]) {
    wing.rotation.z=side*(.053*swell+flight*.581*sin(t*10.44)+.19*waiting);
    wing.rotation.y=-side*(resting?1.03:.26)+side*(.217*breath+.16*waiting);
  }
  pulse(parts,t,Math.max(breath,flight));
}

function lion(parts,{t,roar,asleep,waiting}) {
  parts.body.scale.y*=1+.026*sin(t*1.86)+roar*.087;
  parts.tail.rotation.y=.473*sin(t*1.33)+roar*.43;
  parts.neck.rotation.x=-.072-.423*roar+.36*asleep-.36*waiting;
  parts.head.rotation.y=-.231+.159*cos(t*.81)-.45*waiting;
  parts.head.rotation.x=.096*sin(t*.989)-roar*.199-.11*waiting;
  parts.jaw.rotation.x=roar*.969;
  pulse(parts,t,roar);
}

function whale(parts,{t,dance,asleep,waiting}) {
  const arc=T.MathUtils.clamp((dance-.102)/.753,0,1);
  const height=4*arc*(1-arc);
  parts.body.rotation.x=-tau*T.MathUtils.smoothstep(dance,.304,.804);
  parts.body.rotation.z=.31*waiting;
  parts.head.rotation.y=-.18*waiting;
  parts.head.rotation.z=.047*sin(t*.89)-.12*asleep+.175*waiting;
  parts.jaw.rotation.z=-.14*height;
  parts.tail.rotation.z=.201*sin(t*2.216)+height*.527;
  parts.fluke.rotation.z=.292*sin(t*2.216-1.271)-height*.75;
  for (const [side,fin] of [[-1,parts.finRight],[1,parts.finLeft]]) {
    fin.rotation.x=side*(.258*sin(t*2.717)+height*.887-.62*waiting);
  }
  pulse(parts,t,height);
}

const models={
  dragon:{shape:dragonShape,pose:dragon},
  lion:{shape:lionShape,pose:lion},
  whale:{shape:whaleShape,pose:whale}
};
const states=new Set(['quiet','working','waiting','asleep']);

function variation(id) {
  let seed=2166136261;
  for (const c of String(id)) seed=Math.imul(seed^c.codePointAt(0),16777619);
  return (seed>>>0)/2**32;
}

/**
 * Full crew lifecycle with a dedicated far-zoom level and named rigid pivots.
 * The host owns placement, travel and effects. setPose accepts the host's
 * current breath, flight, roar and dance progress, and optional resting/yaw.
 */
export function build(role,id=role,level='agent') {
  const model=Object.hasOwn(models,role)?models[role]:null;
  if (!model) return null;

  const instance=rig(model.shape,level==='light');
  const {object,parts}=instance;
  object.name=role;
  const offset=variation(id);
  let clock=0,state='quiet',reduced=false,disposed=false,overrides;
  function draw(still) {
    instance.reset();
    instance.setSleeping(state==='asleep');
    if (still && state==='quiet' && !overrides) return;
    const t=still?0:clock*(.91+offset*.18)+offset*3;
    const effort=state==='working'?(still?.52:.26+.33*sin(t*1.9)**2):0;
    model.pose(parts,{
      t,breath:effort,flight:0,roar:effort,dance:effort,
      resting:state==='asleep',asleep:state==='asleep'?1:0,waiting:state==='waiting'?1:0,
      ...overrides
    });
  }
  function setState(value) {
    if (disposed || !states.has(value) || (value===state && !overrides)) return;
    state=value;
    overrides=undefined;
    draw(true);
  }
  return {
    object,parts,setState,boundsFor:instance.boundsFor,
    quiet:()=>setState('quiet'),working:()=>setState('working'),
    waiting:()=>setState('waiting'),asleep:()=>setState('asleep'),
    setPose(values) {
      if (disposed) return;
      overrides=values;
      draw(reduced);
    },
    setReducedMotion(value) {
      if (disposed) return;
      reduced=!!value;
      draw(reduced);
    },
    update(delta) {
      if (disposed || reduced || !Number.isFinite(delta) || delta<=0) return;
      clock+=delta;
      draw(false);
    },
    dispose() {
      if (disposed) return;
      disposed=true;
      instance.dispose();
    }
  };
}
