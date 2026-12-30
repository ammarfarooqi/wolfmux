import { Vector3, Quaternion } from '../../vendor/three.module.min.js';
import { pulse, reach, rise } from './rhythm.js';

const {sin,cos}=Math;
const sides=[-1,1];
const brushes=['-1,0','1,1','-1,1','1,0'];

// Solve the two rigid links in shoulder space. The seam moves with
// the workstation while the shoulder follows the weight of the torso.
const target=new Vector3(),elbow=new Vector3(),axis=new Vector3(),aim=new Quaternion();
function reachDesk(arm,wrist,work,amount,side,brush,x,y,z){
  if(!work.parent||amount<=0)return;
  const upper=wrist.position.length(),lower=brush?.715:side>0?.858:.76;
  work.localToWorld(target.set(x,y,z));
  arm.parent.worldToLocal(target).sub(arm.position);
  const distance=Math.max(.32,Math.min(target.length(),upper+lower-.002));
  const along=(distance*distance+upper*upper-lower*lower)/(2*distance);
  target.normalize();
  elbow.set(side*.73,brush?.65:-.16,.28);
  elbow.addScaledVector(target,-elbow.dot(target)).normalize()
    .multiplyScalar(Math.sqrt(Math.max(0,upper*upper-along*along))).addScaledVector(target,along);
  aim.setFromUnitVectors(axis.copy(wrist.position).normalize(),elbow.normalize());
  arm.quaternion.slerp(aim,amount);
  target.multiplyScalar(distance).addScaledVector(elbow,-upper).normalize().applyQuaternion(aim.invert());
  aim.setFromUnitVectors(axis.set(0,brush?1:-1,0),target);
  wrist.quaternion.slerp(aim,amount);
}

// The shorter, one-piece arms stay aimed at opposite sides of the desktop;
// the mechanic and painter use the linked wrist solver above.
const deskReach={
  lead:[[-.01,-.452,.255],[.211,-.003,.535]],
  reviewer:[[-.21,-.81,.08],[.21,-.81,.08]],
  security:[[-.197,-.234,.507],[.197,-.234,.507]],
  writer:[[.051,-.344,.045],[.044,.004,.331]],
  comms:[[-.095,-.183,.271],[.095,-.183,.271]],
  operator:[[-.924,.858,.219],[.692,-.116,.416]],
  crew:[[-.06,-.352,.031],[.06,-.352,.031]],
};

export function steadyHands(j,job,work){
  const hands=deskReach[job];
  if(!hands||!work.parent)return;
  for(const [index,side] of sides.entries()){
    const arm=j['arm'+side];
    work.localToWorld(target.set(side*.27,.19,-.21));
    arm.parent.worldToLocal(target).sub(arm.position).normalize();
    axis.fromArray(hands[index]).normalize();
    aim.setFromUnitVectors(axis,target);
    arm.quaternion.slerp(aim,.82);
  }
}

// A riveted body moves on the leg pistons. The head tracks the load first,
// then the shoulders take the weight and the wrist catches the rebound.
function mech(j,w,state,m){
  const {p,t,breath:b,sway,action:a,follow:f,side:s,choice}=m;
  const {body,head,hips}=j,left=j['arm-1'],right=j.arm1;
  body.position.y+=.083*b;
  head.position.y+=.049*sin(t-.581);
  if(state==='asleep'){
    right.rotation.x-=.319;
    j.wrist1.rotation.x+=1.094;
    head.rotation.x+=.109*sin(t-.824);
    body.position.y-=.122;
    return;
  }
  body.rotation.y+=.102*sway;
  head.rotation.y+=.124*sin(t*.728);
  if(state==='working'){
    const lower=pulse(p,.119,.426,.787),hit=pulse(p,.278,.382,.613);
    const rebound=pulse(p,.396,.511,.674),sweep=s*(rise(p,.105,.431)-rise(p,.493,.885));
    const look=pulse(p,0,.12,.59),plant=pulse(p,.12,.29,.69);
    const follow=pulse(p,.24,.44,.78);
    if(hips){
      hips.position.x+=s*(.071*look-.156*plant+.042*rebound);
      hips.position.y+=.054*look-.083*plant+.042*rebound;
      hips.rotation.z+=s*.094*plant;
    }
    body.position.x+=s*(.096*plant-.115*follow);
    body.position.y+=.079*pulse(p,.1,.23,.35)-.283*lower+.081*rebound;
    body.rotation.x+=.263*lower-.071*rebound;
    body.rotation.y-=.223*sweep;
    body.rotation.z+=s*(-.104*plant+.087*follow-.039*rebound);
    head.rotation.y+=s*.36*look;
    head.rotation.x+=.186+.342*a;
    head.rotation.z-=.114*sweep;
    left.rotation.x-=.697+.456*a;
    j['wrist-1'].rotation.z+=.289*f;
    right.rotation.z+=.392*sweep;
    right.rotation.x-=.55*pulse(p,0,.176,.344)-.344*lower;
    j.wrist1.rotation.x+=.174+.422*hit-.237*rebound;
    j.wrist1.rotation.y+=.323*sweep;
    w.position.x+=.224*sweep;
    w.scale.setScalar(.001+hit*(1+.279*sin(51*p)));
    w.rotation.z=9*p;
    reachDesk(right,j.wrist1,w,.97,1,false,.033,-.087+.054*rebound,.049);
    reachDesk(left,j['wrist-1'],w,.96,-1,false,-.39,-.087,.089+.057*f);
    return;
  }
  if(state==='waiting')return;
  body.position.x+=.114*sway;
  switch(choice){
    case 0: // Check over one shoulder.
      head.rotation.y+=1.152*s*a;
      body.rotation.y+=.433*s*f;
      head.rotation.x-=.171*f;
      break;
    case 1: { // Take weight on one boot, roll one shoulder, then settle.
      const shoulder=s<0?left:right;
      const windup=pulse(p,.02,.14,.31);
      const lift=pulse(p,.21,.47,.75);
      const rebound=pulse(p,.72,.82,.96);
      if(hips){
        hips.position.x+=s*(-.13*windup+.093*lift);
        hips.position.y-=.054*windup;
      }
      body.position.x+=s*(.055*windup+.081*lift);
      body.position.y+=-.031*windup+.061*lift+.035*rebound;
      body.rotation.z+=s*(.08*windup-.124*lift+.036*rebound);
      head.rotation.y+=s*(.19*windup+.27*lift);
      head.rotation.x+=.09*windup-.12*lift+.052*rebound;
      shoulder.rotation.z+=s*(-.07*windup+.34*lift-.082*rebound);
      shoulder.rotation.x+=.1*windup-.14*lift+.046*rebound;
      break;
    }
    case 2: // Shift onto one boot.
      body.position.x+=.322*s*f;
      body.rotation.z-=.214*s*a;
      head.rotation.z+=.323*s*f;
      if(j.foot1)j['foot'+(-s)].rotation.x-=.515*a;
      break;
    default: // Look up and let the claw hang loose.
      head.rotation.x-=.693*a;
      head.rotation.z+=.342*s*f;
      body.rotation.x-=.192*f;
      left.rotation.z-=.481*f;
      j['wrist-1'].rotation.z+=.735*a;
  }
}

export function restPainter(j,asleep){
  for(const key of brushes){
    const side=key[0]==='-'?-1:1;
    const upper=key.endsWith('1');
    const arm=j['arm'+key],brush=j['brush'+key];
    arm.rotation.z-=side*(asleep?(upper?2.03:1.57):(upper?1.47:.96));
    arm.rotation.y+=side*(asleep?.44:.24);
    brush.scale.setScalar(.001);
  }
}

// Proximal muscles lead the tips. Each arm curls at a different speed and
// reaches the paper in turn. Resting brushes always curl away from the desk.
function painter(j,w,state,m){
  const {t,p,breath:b,sway,action:a,follow:f,choice,side:s}=m;
  const body=j.body,head=j.head;
  const asleep=state==='asleep',work=state==='working',wait=state==='waiting';
  const idle=!asleep&&!work&&!wait;
  const energy=idle?.32:asleep?.39:1;
  body.position.y+=energy*.118*b;
  body.scale.y+=energy*.064*sin(t-.311);
  head.rotation.z+=energy*.151*sin(t-.73);
  head.rotation.y+=energy*.148*sway;
  if(work){
    body.position.x+=.194*s*a;
    body.rotation.x+=.161+.144*f;
    head.rotation.x+=.247*a;
    head.rotation.y-=.422*s*a;
    w.rotation.y=.482*s*f;
  } else if(wait){
    const huff=pulse(p,0,.187,.49)+pulse(p,.491,.715,.947);
    body.position.y+=.19*huff;
    head.rotation.y+=.774*s*a;
    head.rotation.z-=.28*f;
    body.rotation.z+=.173*s*huff;
  } else if(!asleep){
    body.rotation.z+=.041*sway;
    if(choice===0){head.rotation.y+=.36*s*a;body.rotation.y+=.123*s*f;}
    if(choice===1){body.scale.y+=.069*a;head.rotation.x-=.17*f;}
    if(choice===2){head.rotation.z+=.188*s*a;head.rotation.y+=.155*s*f;}
    if(choice===3){body.position.x+=.116*s*a;body.rotation.z-=.092*s*f;}
  }
  for(let i=0;i<4;i++){
    const key=brushes[i],arm=j['arm'+key],brush=j['brush'+key];
    const d=key[0]==='-'?-1:1;
    const u=t*(.766+.144*i)+i*2.301;
    const curl=sin(u+.248*sin(.767*u));
    if(work){
      const lead=(i+choice)%3;
      const stroke=lead<2?reach(p,.233*lead):.435*pulse(p,.207,.721,.984);
      arm.rotation.y-=d*(.424+.703*stroke+.134*curl);
      arm.rotation.z+=d*(.29*curl-.161*stroke);
      brush.rotation.z+=d*(.456*cos(u-.73)-.483*stroke);
      const upper=key.endsWith('1');
      reachDesk(arm,brush,w,.89+.09*stroke,d,true,d*(upper?.34:.2),
        .206+.054*stroke,upper?-.142:.112);
    } else if(asleep){
      arm.rotation.z+=d*.07*curl;
      arm.rotation.y+=d*.057*cos(u-.436);
      arm.rotation.x+=d*.052*sin(u-1.037);
    } else if(wait){
      arm.rotation.z+=d*(-.241+.178*curl+.14*sin(2.312*u));
      arm.rotation.y+=d*(.426+.129*cos(u-.436));
      arm.rotation.x+=d*.061*sin(u-1.037);
    } else {
      const stretch=choice===1?.21*reach(p,.093*i):.062*f;
      arm.rotation.z+=d*(.065*curl+stretch);
      arm.rotation.y+=d*.057*cos(u-.436);
      arm.rotation.x+=d*.036*sin(u-1.037);
    }
    const foot=j['foot'+sides[i%2]+','+sides[i>>1]];
    foot.rotation.x+=(asleep?.074:idle?.089:.32)*sin(u-.55);
  }
}

export const acting={builder:mech,designer:painter};
