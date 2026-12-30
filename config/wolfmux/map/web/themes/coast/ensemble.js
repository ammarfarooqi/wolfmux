import { pulse, reach, rise } from './rhythm.js';

const {sin,cos,PI}=Math;
const sides=[-1,1];

// Lead with the gaze, then transfer weight to the supporting foot. The
// species-specific movement below gives the hands and secondary joints a
// separate rhythm. Feet stay planted except during a step or toe tap.
function posture(j,state,m){
  const {body,head}=j;
  const {t,p,breath:b,sway,action:a,follow:f,side:s,choice}=m;
  const stiff=!!j.crest,hover=!!(j.wing1||j.rotor1);
  const flex=stiff?.55:1;
  body.position.y+=(hover?.154:.083)*b;
  head.position.y+=.047*sin(t-.641);
  head.rotation.x+=.065*flex*sin(t-.963);
  if(state==='asleep'){
    head.rotation.z+=.114*flex*sin(t*.768);
    body.rotation.x+=.049*flex*b;
    return;
  }
  body.rotation.y+=.091*sway;
  head.rotation.y+=.146*sin(t*.71);
  if(state==='working')return;
  if(state==='waiting'){
    const drum=pulse(p,0,.182,.35)+.762*pulse(p,.382,.533,.693);
    head.rotation.y+=s*(.716*a-.268*drum);
    head.rotation.x+=.285*drum;
    body.position.x+=.188*s*f;
    body.rotation.z-=.113*s*flex*f;
    if(j.foot1)j['foot'+s].rotation.x-=.653*drum;
    if(j['arm-1'])j['arm-1'].rotation.z-=.296*drum;
    return;
  }
  body.position.x+=.092*sway;
  switch(choice){
    case 0: // Watch a neighbour.
      head.rotation.y+=.979*s*a;
      body.rotation.y+=.481*s*f;
      head.rotation.z+=.174*s*f;
      break;
    case 1: // Roll back, stretch up and relax.
      body.position.y+=.164*f;
      body.rotation.x-=.237*flex*f;
      head.rotation.x-=.515*a;
      if(j['arm-1'])j['arm-1'].rotation.z-=.442*f;
      break;
    case 2: // Rock from heel to toe.
      body.position.x+=.242*s*a;
      body.rotation.z-=.149*flex*s*f;
      head.rotation.z+=.263*flex*s*f;
      if(j.foot1)j['foot'+(-s)].rotation.x-=.431*f;
      break;
    default: // A small double take.
      head.rotation.y+=s*(.664*a-.454*pulse(p,.471,.591,.743));
      head.rotation.x+=.278*f;
      body.rotation.y+=.191*s*f;
  }
}

function captain(j,w,state,m){
  const {t,action:a,follow:f,choice,side:s}=m;
  j.tail.rotation.z-=.263+.179*sin(t-.782);
  j.tail.rotation.y+=.427*sin(t*.893);
  if(state==='asleep'){j.arm1.rotation.x+=.733;return;}
  if(state==='working'){
    // Find a bearing, bring the scope up, then point at the chart.
    j.head.rotation.y+=.714*s*a;
    j.head.rotation.x+=.312-.539*f;
    j.body.rotation.y+=.342*s*f;
    j.arm1.rotation.x-=.837*a;
    j.arm1.rotation.y-=.678*f;
    j.tool.rotation.z+=.718*f;
    j['arm-1'].rotation.x-=.542+.544*reach(m.p,.247);
    w.rotation.y+=1.738*s*f;
  } else {
    j.arm1.rotation.x+=.646;
    if(state==='waiting'){
      j.tail.rotation.y+=.831*sin(t*2.167)*a;
      j['arm-1'].rotation.x-=1.206*f;
    } else if(choice===3){
      j['arm-1'].rotation.x-=2.373*f;
      j.head.rotation.z+=.254*a;
    } else j.tail.rotation.z-=.649*f;
  }
}

function owl(j,w,state,m){
  const {p,t,action:a,follow:f,side:s,choice}=m;
  const lens=j.tool;
  if(state==='working'){
    const read=rise(p,.16,.473)-rise(p,.598,.897);
    j.body.rotation.x+=.147+.268*read;
    j.head.rotation.y+=.643*a;
    j.head.rotation.z-=.418*f;
    lens.position.x-=.467*read;
    lens.position.y-=.605*f;
    lens.position.z+=.652*f;
    lens.rotation.x+=.788*f;
    j.arm1.rotation.z-=.467*f;
    j['arm-1'].rotation.x-=.642+.526*a;
    w.rotation.z=.159*a*s;
  } else {
    const rest=state==='asleep';
    lens.position.y-=.667;
    lens.rotation.z-=.624;
    j.arm1.rotation.z-=.705;
    if(rest)return;
    const ruffle=choice===1?.887*f:.146*sin(t-.451);
    j['arm-1'].rotation.z-=ruffle;
    j.head.rotation.y+=(state==='waiting'?.593:.341)*a*s;
    j.head.rotation.z+=.311*f;
  }
}

function scanner(j,w,state,m){
  const {p,t,action:a,follow:f,side:s,choice}=m;
  if(state==='asleep'){j.body.position.y-=.338;return;}
  const work=state==='working',wait=state==='waiting';
  for(const d of sides)j['rotor'+d].rotation.y=d*(work?7.421:3.814)*t;
  if(work){
    const dip=pulse(p,.238,.459,.797),recoil=pulse(p,.454,.573,.763);
    j.body.position.z+=.14*dip;
    j.body.position.y+=.39+.106*pulse(p,0,.21,.374)-.066*dip+.067*recoil;
    j.body.position.x+=.175*s*a;
    j.body.rotation.x+=.21*a-.198*f;
    j.tool.position.y-=.044*dip;
    j.head.rotation.y+=.523*s*a;
    w.position.x+=.346*s*f;
  } else {
    j.tool.position.y+=.222;
    j.body.position.x+=.273*sin(t*.741);
    j.body.rotation.z+=.201*sin(t*.741-.562);
    if(wait){
      j.body.position.y+=.29*pulse(p,.072,.19,.546);
      j.body.rotation.y+=.577*s*f;
    } else if(choice===1)j.body.position.y+=.538*a;
    else j.body.position.z-=.31*f;
  }
}

function knight(j,w,state,m){
  const {p,t,action:a,follow:f,side:s}=m;
  j.crest.rotation.z+=.212*sin(t-1.013);
  if(state==='asleep')return;
  if(state==='working'){
    // Two deliberate steps, keeping the spear upright through the turn.
    const step=pulse(p,.059,.257,.493),back=pulse(p,.559,.756,.972);
    j['foot'+s].position.y+=.243*step;
    j['foot'+(-s)].position.y+=.23*back;
    j.body.position.x+=.396*s*f;
    j.body.rotation.y+=.883*s*f;
    j.head.rotation.y+=.611*s*a;
    j.shield.position.y+=.258*step-.103*back;
    j.tool.rotation.z-=.227*step;
    j.crest.rotation.z-=.514*s*reach(p,.205);
    w.rotation.y+=1.736*s*a;
  } else {
    j.shield.position.y-=.232;
    j.head.rotation.y+=.232*s*a;
    j.tail.rotation.x+=.122*sin(t-.691);
    if(state==='waiting'){
      j.tool.position.y+=.26*pulse(p,0,.242,.382);
      j.shield.rotation.y+=.638*f;
    } else j.crest.rotation.z-=.348*s*f;
  }
}

function snail(j,w,state,m){
  const {t,p,sway,action:a,follow:f,side:s,choice}=m;
  const sleep=state==='asleep';
  j.shell.rotation.z+=.134*sin(t-.664);
  j.lamp.rotation.z+=.272*sin(t-1.183);
  for(const d of sides){
    const stalk=j['eye'+d],sight=t*(d<0?.769:1.123)+d;
    stalk.rotation.z+=.319*sin(sight);
    stalk.rotation.x+=.193*cos(sight*.663);
    if(sleep)stalk.scale.y*=.61;
  }
  if(sleep)return;
  if(state==='working'){
    j.body.position.x-=.194*f;
    j.head.rotation.x+=.511*a;
    j.head.rotation.z-=.346*f;
    j.eye1.rotation.x+=.449*a;
    j['eye-1'].rotation.x+=.509*f;
    j.lamp.rotation.z-=.546*f;
    w.rotation.z+=PI*(rise(p,.173,.551)-rise(p,.696,.962));
  } else if(state==='waiting'){
    j.eye1.rotation.z+=.731*a;
    j['eye-1'].rotation.z-=.619*f;
    j.lamp.rotation.z+=.652*a;
  } else {
    j.shell.rotation.z-=.141*sway;
    j.head.position.y+=.194*f;
    if(choice===2)j.shell.rotation.z-=.32*s*a;
  }
}

function ibis(j,w,state,m){
  const {t,p,action:a,follow:f,side:s,choice}=m;
  const head=j.head;
  head.position.y+=.079*sin(t-.438);
  head.rotation.z+=.112*sin(t-.763);
  if(state==='working'){
    const line=rise(p,.132,.754)-rise(p,.764,.967);
    const strokes=sin(line*17.28)*a;
    j.body.rotation.x+=.167+.295*f;
    head.rotation.x+=.369*a;
    head.rotation.y+=.353*line;
    head.position.y-=.332*f;
    j.arm1.rotation.x-=.602+.48*a;
    j.arm1.position.x+=.549*line;
    j.tool.rotation.z+=.232*strokes+.382*line;
    j.tool.rotation.x+=.606*f;
    w.position.x+=.275*line;
  } else {
    j.arm1.rotation.y+=.592;
    j.tool.rotation.z+=.245;
    if(state==='asleep'){head.position.y-=.283;return;}
    if(state==='waiting')j['arm-1'].rotation.z-=.362*f;
    else if(choice===2){
      head.rotation.y+=.782*s*a;
      head.position.y-=.396*f;
      head.rotation.x+=.53*a;
    }
  }
}

function courier(j,w,state,m){
  const {t,p,action:a,follow:f,side:s,choice}=m;
  const sleeping=state==='asleep',working=state==='working';
  const beat=working?4.771:state==='waiting'?3.481:1.852;
  for(const d of sides){
    const u=t*beat+d*.174;
    j['wing'+d].rotation.y+=d*(sleeping?1.128:.432+(.41+(working?.371:.217)*a)*sin(u));
    j['antenna'+d].rotation.z+=d*.193*sin(t*1.687-d*.652);
  }
  if(sleeping)return;
  j.dish.rotation.z+=.226*sin(t*.567);
  if(working){
    j.body.rotation.z-=.669*f;
    j.body.position.y+=.435*a;
    j.body.position.x+=.427*s*f;
    j.body.rotation.y+=.663*s*a;
    j.dish.rotation.z+=.872*f;
    j.head.rotation.y-=.456*s*f;
    j.arm1.rotation.x-=1.194*a;
    j['arm-1'].rotation.x-=1.067*reach(p,.208);
    w.rotation.y+=PI*2*rise(p,.227,.816);
  } else if(state==='waiting'){
    j.antenna1.rotation.z+=.761*a;
    j.body.rotation.z-=.473*f;
  } else {
    j.body.position.z-=.311*f;
    if(choice===3)j.dish.rotation.z-=.868*a;
  }
}

function mechanic(j,w,state,m){
  const {t,p,action:a,follow:f,choice}=m;
  const arm=j['arm-1'];
  j.ear1.rotation.z+=.162*sin(t*1.537);
  j['ear-1'].rotation.z-=.181*sin(t*1.328-.562);
  if(state==='working'){
    const tighten=pulse(p,.174,.39,.558)+.733*pulse(p,.511,.67,.894);
    const wind=pulse(p,0,.155,.316);
    j.body.position.y+=.144*wind-.198*tighten;
    j.body.rotation.z+=.164*wind-.327*tighten;
    j.body.rotation.x+=.296*f;
    arm.rotation.y+=1.168*a;
    arm.rotation.x+=.809*tighten;
    arm.rotation.z+=.575*tighten-.329*wind;
    j.tool.rotation.z+=.641*tighten;
    j.arm1.rotation.x-=.464+.602*f;
    j.head.rotation.z+=.354*tighten;
    w.rotation.y+=PI*.5*(rise(p,.21,.376)+rise(p,.542,.676));
  } else {
    // Rest the handle against the shoulder. Only the free hand moves.
    arm.rotation.y-=.538;
    arm.rotation.z+=.26;
    j.tool.rotation.z-=.665;
    if(state==='asleep')return;
    if(state==='waiting'){
      j.ear1.rotation.z+=.659*a;
      j.arm1.rotation.z-=.964*f;
    } else if(choice===1||choice===3){
      j.arm1.rotation.z+=1.651*a;
      j.arm1.rotation.y-=.384*f;
      j.head.rotation.z+=.336*f;
    }
  }
}

function bot(j,w,state,m){
  const {p,action:a,follow:f,side:s,choice}=m;
  if(state==='working'){
    j.body.position.x+=.415*s*a;
    j.body.rotation.z-=.418*s*f;
    j.head.rotation.x+=.498*a;
    j.arm1.rotation.x-=.926+.881*f;
    j['arm-1'].rotation.x-=.755+.931*reach(p,.214);
    w.rotation.z+=.314*s*f;
    w.position.y+=.189*pulse(p,.358,.56,.849);
  } else if(state==='waiting'){
    j.body.position.x+=.279*s*pulse(p,.053,.192,.367);
    j.arm1.rotation.z+=1.235*f;
  } else if(state!=='asleep'&&choice===1){
    j.arm1.rotation.z+=1.456*f;
    j['arm-1'].rotation.z-=1.326*a;
  }
  // The wheel follows chassis travel without sliding on the ground.
  j.wheel.position.x=j.body.position.x;
  j.wheel.rotation.z=-j.wheel.position.x/.416;
}

const roles={lead:captain,reviewer:owl,checker:scanner,security:knight,reader:snail,
  writer:ibis,comms:courier,operator:mechanic,crew:bot};
export function ensemble(job){
  const role=roles[job]||bot;
  return (j,w,state,m)=>{
    posture(j,state,m);
    role(j,w,state,m);
  };
}
