import * as T from '../../vendor/three.module.min.js';
import { bake, ball, box, group, stick } from './forms.js';

// One event, one flight. The same simulation clock drives the route, actors,
// label and completion promise. There are no background timers.
export function postOffice(root,lookup) {
  const flights=new Set();
  const paper=new T.MeshBasicMaterial({vertexColors:true});
  const thread=new T.MeshBasicMaterial({vertexColors:true,depthTest:false,transparent:true,opacity:.92,depthWrite:false});
  const orange=0xffac23, cream=0xfff9d8, ink=0x74361c;
  function play(event,instant) {
    const sender=lookup(event.by || event.from), receiver=lookup(event.to);
    const start=sender?.labelAnchor.position ?? receiver?.labelAnchor.position;
    const end=receiver?.labelAnchor.position ?? start;
    if(!start)return {done:Promise.resolve()};
    const a=start.clone(), b=end.clone(), length=a.distanceTo(b);
    const across=length>10, scale=across?1.37:.498;
    const mid=a.clone().lerp(b,.5);
    mid.y+=across?Math.min(16,length*.537):2.5;
    if(!length){a.y-=.65;b.y+=1.23;}
    const path=new T.QuadraticBezierCurve3(a,mid,b);
    const layer=group(root),object=group(layer),labelAnchor=group(object,0,1.067*scale,0);
    const trail=group(layer), carrier=group(object);
    carrier.rotation.x=-.57;
    carrier.scale.setScalar(scale);
    const body=group(carrier), note=event.kind==='message';
    box(body,ink,0,0,0,1.658,1.166,.217,.083);
    box(body,note?cream:orange,0,0,.064,1.544,1.028,.203,.085);
    if(note) {
      for(const s of [-1,1])stick(body,orange,[s*.729,.437,.174],[0,-.117,.174],.049);
      ball(body,0xed552e,0,-.092,.178,.147,.147,.054);
    } else {
      box(body,cream,0,0,.182,.183,1.035,.042);
      box(body,cream,0,0,.182,1.546,.157,.042);
    }
    bake(body,paper);
    const wings=[-1,1].map(side=>{
      const wing=group(carrier,.766*side,.015,0);
      for(let k=0;k<3;k++) {
        const f=ball(wing,k===0?orange:cream,side*(.389-.095*k),.403-k*.229,0,.562-k*.11,.149,.093);
        f.rotation.z=side*.434;
      }
      bake(wing,paper);
      return wing;
    });
    const n=Math.max(8,Math.floor(length/scale*1.38));
    for(let i=0;i<n;i++){
      const p=path.getPoint(i/n),q=path.getPoint((i+.595)/n);
      stick(trail,i%3?cream:orange,p.toArray(),q.toArray(),.069*scale);
    }
    for(const pt of [a,b])ball(trail,orange,pt.x,pt.y,pt.z,.189*scale);
    bake(trail,thread).renderOrder=3;
    let resolve;
    const done=new Promise(f=>resolve=f);
    const flight={
      elapsed:0,
      duration:instant?2:across?3.8:2.25,
      stationary:instant,
      step(t) {
        path.getPoint(t,object.position);
        if(instant)return;
        for(const [i,g] of wings.entries())g.rotation.z=(i?1:-1)*.387*Math.sin(t*TAU*6);
        carrier.rotation.z=(b.x>a.x?1:-1)*(.5-t)*.636;
        if(sender?.gesture)sender.gesture(1-t,'send');
        if(receiver?.gesture)receiver.gesture(t,'receive');
      },
      finish(){
        if(!flights.delete(flight))return;
        layer.removeFromParent();
        layer.traverse(o=>o.geometry?.dispose());
        resolve();
      },
    };
    flights.add(flight);
    flight.step(instant?.5:0);
    return {object,labelAnchor,done};
  }
  function finish(){for(const f of flights)f.finish();}
  const TAU=2*Math.PI;
  return {play,finish,update(delta){
    for(const f of flights) {
      f.elapsed+=delta;
      const t=Math.min(1,f.elapsed/f.duration);
      if(!f.stationary)f.step(t);
      if(t>=1)f.finish();
    }
    return flights.size>0;
  },dispose(){finish();paper.dispose();thread.dispose();}};
}
