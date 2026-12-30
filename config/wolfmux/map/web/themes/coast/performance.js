import { ensemble } from './ensemble.js';
import { acting, steadyHands } from './acting.js';
import { figureStance } from './poses.js';
import { rhythm } from './rhythm.js';
import { TAU } from './forms.js';

const {sin,PI}=Math;

function react(root,j,kind,k,t){
  switch(kind) {
    case 'task_accepted':
    case 'task_unblocked':
      root.position.y+=.59*k;
      root.rotation.z+=.174*k*sin(TAU*t);
      j.head.rotation.x-=.393*k;
      if(j.arm1)j.arm1.rotation.z+=.841*k;
      break;
    case 'task_reopened':
      root.scale.y*=1-.178*k;
      j.head.rotation.x+=.443*k;
      j.body.rotation.x+=.191*k;
      break;
    case 'task_blocked':
      j.head.rotation.y+=.422*k*sin(3*TAU*t);
      break;
    case 'agent_rotated':
      root.rotation.y+=TAU*t;
      root.position.y+=.17*k;
      break;
    case 'send':
      j.body.rotation.y-=.471*k;
      j.head.rotation.x-=.365*k;
      if(j.arm1)j.arm1.rotation.x-=1.14*k;
      else j.head.rotation.z+=.322*k;
      root.position.y+=.157*k;
      break;
    default:
      j.body.rotation.x-=.227*k;
      j.head.rotation.x+=.339*k*sin(TAU*t);
      root.position.y+=.241*k;
  }
}

export function perform({root,joints:j,job,seed,state,work,seat,stationHeading=root.rotation.y}) {
  const {activity}=state;
  const act=acting[job]||ensemble(job),sample=rhythm(seed,activity,job,seat);
  const stance=figureStance(root,j,job,activity,stationHeading);
  const waiting=activity==='waiting',quiet=activity==='quiet'||activity==='unknown';
  const parts=[root,...Object.values(j),work];
  const rest=parts.map(p=>({r:p.rotation.clone(),v:p.position.clone(),s:p.scale.clone()}));
  const move={
    impulse:0,
    gesture(progress,kind) {
      const peak=sin(progress*PI);
      if(peak<=move.impulse)return;
      move.impulse=peak;
      move.kind=kind;
      move.progress=progress;
    },
    update(seconds,still) {
      for(let i=0;i<parts.length;i++){
        const p=parts[i],pose=rest[i];
        p.position.copy(pose.v);
        p.rotation.copy(pose.r);
        p.scale.copy(pose.s);
      }
      stance.apply();
      if(still||activity==='stopped'){
        if(waiting)stance.invite(0);
        if(activity==='working')steadyHands(j,job,work);
        return;
      }
      const motion=sample(seconds);
      if(stance.landed||stance.parked){
        j.head.rotation.x+=.034*motion.breath;
        j.head.rotation.z+=.023*sin(motion.t);
        return;
      }
      if(waiting){
        const progress=motion.p;
        motion.p=0;
        motion.action=0;
        motion.follow=0;
        motion.breath*=.36;
        motion.sway*=.32;
        act(j,work,activity,motion);
        stance.invite(progress);
        return;
      }
      if(quiet){
        motion.action*=.47;
        motion.follow*=.47;
        motion.breath*=.53;
        motion.sway*=.43;
      }
      act(j,work,activity,motion);
      if(move.impulse)react(root,j,move.kind,move.impulse,move.progress);
      if(activity==='working')steadyHands(j,job,work);
    }
  };
  return move;
}
