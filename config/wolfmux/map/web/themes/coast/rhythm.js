import { random, TAU } from './forms.js';

const {sin,cos,min,max}=Math;
export function ease(t) {
  t=max(0,min(1,t));
  return t*t*(3-2*t);
}
export const rise=(p,a,b)=>ease((p-a)/(b-a));
export const pulse=(p,a,b,c)=>rise(p,a,b)-rise(p,b,c);

// Shift weight back before reaching, carry past the mark, then recover.
// Outside 0..1 even the delayed joints have returned to rest.
export function reach(p,lag=0){
  const u=(p-lag)/(1-lag);
  return -.16*pulse(u,0,.133,.257)+1.065*rise(u,.131,.404)
    -.065*rise(u,.404,.502)-rise(u,.591,.906)-.057*pulse(u,.805,.91,1);
}

// A reproducible sequence of unequal actions and rests. Sampling by scene
// time keeps the same performance through updates that rebuild a table.
export function rhythm(seed,activity,job,seat){
  const dice=random('coast/'+seed);
  const work=activity==='working',wait=activity==='waiting';
  const idle=activity==='quiet'||activity==='unknown';
  const slowIdle=job==='designer'&&idle;
  const gestureCount=idle&&job!=='builder'&&job!=='designer'?3:4;
  const pace=(job==='reader'?1.43:job==='checker'||job==='comms'?.86:1)*(.86+dice()*.29);
  const rate=(activity==='asleep'?1.39:slowIdle?1.37:2.19)/pace;
  // Adjacent seats start far apart even when their seeded breathing rates happen to match.
  const variation=dice();
  const phase=seat==null?variation*TAU:(seat*.381966+variation*.038)%1*TAU;
  const score=[];
  let end=0,choice=0;
  for(let i=0;i<24;i++){
    const duration=pace*(work?1.046+dice()*.845:wait?1.093+dice()*.908:1.725+dice()*1.342);
    const rest=dice();
    const start=end+pace*(work?.035+rest*.218:wait?.54+rest*.91:slowIdle?1.22+rest*1.05:.24+rest*.924);
    end=start+duration;
    choice=(choice+1+Math.floor(dice()*(gestureCount-1)))%gestureCount;
    score.push({start,end,duration,choice,side:dice()>.5?1:-1,force:.842+.304*dice()});
  }
  const offset=dice()*end;
  const motion={};
  return seconds=>{
    const time=(seconds+offset)%end;
    let i=0;
    while(time>score[i].end)i++;
    const beat=score[i];
    const p=max(0,(time-beat.start)/beat.duration);
    const t=seconds*rate+phase;
    const wave=t+.216*sin(t*.377+phase)+.073*sin(t*.736);
    motion.p=p;
    motion.t=wave;
    motion.breath=.84*sin(wave)-.16*cos(wave*2-.614);
    motion.sway=sin(.529*t+phase)+.247*sin(.857*t);
    motion.choice=beat.choice;
    motion.side=beat.side;
    motion.action=reach(p)*beat.force;
    motion.follow=reach(p,.11)*beat.force;
    return motion;
  };
}
