// Scene owns event selection, replay and cooldowns. The theme only owns
// the pose requested by the scene and advances it on the render clock.
export const clamp=t=>Math.max(0,Math.min(1,t));
export const smooth=t=>clamp(t)**2*(3-2*clamp(t));
export const skipped=(completed=false)=>({skipped:true,completed,done:Promise.resolve(completed),cancel(){}});

export function moveClock() {
  let active=null;
  function start(duration,draw,reset) {
    if(active)return skipped();
    let resolve;
    const done=new Promise(f=>resolve=f);
    const run={elapsed:0,duration,draw,end(completed){
      if(active!==run)return;
      active=null;
      reset(completed);
      resolve(completed);
    }};
    active=run;
    draw(0);
    return {done,cancel:()=>run.end(false)};
  }
  return {start,
    get busy(){return !!active;},
    cancel(){active?.end(false);},
    update(delta){
      const run=active;
      if(!run)return;
      run.elapsed+=Math.max(0,delta);
      if(run.elapsed>=run.duration)run.end(true);
      else run.draw(run.elapsed/run.duration);
    }
  };
}
