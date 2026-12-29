import * as T from '../vendor/three.module.min.js';
import { bake, group, hash } from './coast/forms.js';
import { postOffice } from './coast/post.js';
import { island, landmark, ocean } from './coast/bay.js';
import { workspace } from './coast/workspaces.js';
import { desk, table, wolf } from './coast/crew.js';

export const palette = { '--bay-ink':'#102837', '--bay-paper':'#fffbed', '--bay-sun':'#ffc54d' };
const colors=['#ef492f','#4486e9','#ef9c17','#8051ce','#f1607d','#0fa297','#c63f3c'];
const rad=Math.PI/180;
function preset(x,y,z,height,angle=37,turn=0) {
  const d=115, a=angle*rad;
  return { projection:'orthographic',viewHeight:height,zoom:1,target:[x,y,z],
    position:[x+d*Math.cos(a)*Math.sin(turn),y+d*Math.sin(a),z+d*Math.cos(a)*Math.cos(turn)] };
}
function seats(n) {
  if (n<=3) return [[0,.615,n]];
  if (n===4) return [[0,.522,4]];
  if (n<=6) return [[-3.146,-.747,3],[2.713,1.204,n-3]];
  if (n<=10) return [[-3.75,-1.938,3],[3.202,-1.167,3],[-.302,3.568,n-6]];
  if (n<=16) return [[-4.14,-2.577,4],[3.065,-2.424,4],[-3.632,3.051,Math.ceil((n-8)/2)],[4.084,3.66,Math.floor((n-8)/2)]];
  const count=Math.ceil(n/4),cols=Math.ceil(Math.sqrt(count));
  return Array.from({length:count},(_,i)=>[(i%cols-(cols-1)/2)*7,(Math.floor(i/cols)-(Math.ceil(count/cols)-1)/2)*6,Math.min(4,n-i*4)]);
}
function arrangement(snapshot) {
  const list=snapshot.projects.flatMap(p=>p.teams).filter(t=>t.state!=='stopped').map(t=>{
    const crew=t.agents.filter(a=>a.state!=='stopped').sort((a,b)=>Number(b.kind==='lead')-Number(a.kind==='lead') || hash(a.id)-hash(b.id));
    const n=crew.length;
    const [rx,rz]=n<=1?[4.945,4.119]:n<=4?[6.304,5.68]:n<=6?[7.714,5.94]:n<=10?[9.302,7.783]:n<=16?[10.483,9.37]:[Math.ceil(Math.sqrt(n/4))*5,Math.ceil(Math.sqrt(n/4))*4.5];
    return {t,crew,rx,rz};
  });
  list.sort((a,b)=>Number(b.t.is_hub)-Number(a.t.is_hub) || b.crew.length-a.crew.length || hash(a.t.id)-hash(b.t.id));
  const spots=[[0,0],[-13.6,-21.1],[13.8,-20.21],[-13.64,19.66],[14.167,18.67],[-24.199,.75],[24.423,.234]];
  return list.map((v,i)=>{
    let [x,z]=spots[i] || [Math.sin(i*2.4)*Math.sqrt(i)*14,Math.cos(i*2.4)*Math.sqrt(i)*14];
    if(list.length===2) [x,z]=[i?10:-10,i?2:-2];
    return {...v,x,z,idx:i,color:colors[i%colors.length]};
  });
}
function prepareSun(span) {
  const sun = new T.DirectionalLight(0xffeed7,2.496);
  sun.position.set(-51,68,31);
  sun.castShadow=true;
  sun.shadow.mapSize.set(4096,4096);
  Object.assign(sun.shadow.camera,{left:-span,right:span,bottom:-span,top:span,near:1,far:200});
  sun.shadow.camera.updateProjectionMatrix();
  sun.shadow.normalBias=.016;
  sun.shadow.bias=-.000095;
  sun.shadow.radius=2;
  return sun;
}
export function createWorld(snapshot,{reducedMotion=false}={}) {
  const root=group(), sea=ocean(), layer=group(root);
  root.add(sea);
  const solid=new T.MeshLambertMaterial({vertexColors:true});
  const lagoon=new T.MeshBasicMaterial({transparent:true,vertexColors:true,side:T.DoubleSide,depthWrite:false});
  const selection=new T.MeshBasicMaterial({color:0xffff9d});
  const proxy=new T.MeshBasicMaterial({visible:false});
  const unit=new T.BoxGeometry();
  const sun=prepareSun(47);
  const teams=new Map(), agents=new Map(), states=new Map();
  const animations=new Map(), landmarks=[], actors=[], updates=[], changed=new Set();
  const post=postOffice(root,id=>id==='human'?person:agents.get(id));
  const quiet=solid.clone();
  quiet.color.set(0xc1d8e5);
  let level='machine', hovered=null, focused=null;
  function visibility() {
    for(const entry of landmarks)entry.mesh.visible=level==='machine' || level==='team' && entry.id===focused;
    for(const entry of actors)entry.ring.visible=hovered===entry.id;
  }
  let person=null, dirty=true, firstSample=true, data=snapshot;
  const camera={near:.1,far:370,overview:preset(0,0,0,48),limits:{ minZoom:.28,maxZoom:13,minPolar:.27,maxPolar:1.46,panBox:[-60,-60,60,60]}};
  function entity(x,y,z,w,h,d,focus,color,reuse) {
    const object=reuse?.object || new T.Mesh(unit,proxy);
    layer.add(object);
    object.position.set(x,y,z);
    object.scale.set(w,h,d);
    const labelAnchor=reuse?.labelAnchor || group(layer);
    labelAnchor.position.set(x,y+h/2,z);
    const bounds=new T.Box3().setFromCenterAndSize(object.position,object.scale);
    return Object.assign(reuse||{},{object,labelAnchor,bounds,focus,color});
  }
  function release(node) {
    node.traverse(o=>{if(o.geometry && o.geometry!==unit)o.geometry.dispose();});
    node.clear();
  }
  function stateOf(a){
    return states.get(a.id) || {activity:'unknown',job:a.kind==='lead'?'lead':'crew'};
  }
  // Keep pick proxies and anchors stable. State changes replace the geometry
  // of a single shared table, while activity lights update independently.
  function build({t,crew,rx,rz,x,z,idx,color},previous) {
    const team=entity(x,-.764,z,rx*1.86,1.48,rz*1.86,preset(x,t.is_hub?1.94:1.066,z,Math.max(rx*1.891,rz*1.656+4.728,t.is_hub?16.15:13.8),36),color,previous.teams.get(t.id));
    team.labelAnchor.position.set(x,-1.602,z+rz*1.114);
    teams.set(t.id,team);
    const site=group(layer), g=group(site,x,0,z), trees=group(site,x,0,z), tower=group(site,x,0,z);
    const shelf=island(g,rx,rz,t.id,idx,t.is_hub,seats(crew.length),trees);
    let finish=solid, lastLight;
    bake(trees,solid);
    landmarks.push({mesh:trees,id:t.id},{mesh:tower,id:t.id});
    function lighting(){
      const urgent=data.trouble.some(i=>i.team===t.id && ['approval','blocked','lead_down'].includes(i.kind));
      const busy=crew.some(a=>states.get(a.id)?.activity==='working');
      const light=urgent?'urgent':busy?'busy':'quiet';
      if(light===lastLight)return;
      lastLight=light;
      finish=busy||urgent?solid:quiet;
      release(tower);
      landmark(tower,rx,rz,color,idx,t.is_hub,urgent,busy);
      bake(tower,finish);
      site.traverse(o=>{if(o.material===solid || o.material===quiet)o.material=finish;});
      world.shadowDirty=true;
    }
    updates.push(lighting);
    crew.sort((a,b)=>Number(b.kind==='lead')-Number(a.kind==='lead') ||
      String(states.get(a.id)?.job).localeCompare(String(states.get(b.id)?.job)));
    const water=new T.Mesh(shelf,lagoon);
    water.position.set(x,-1.588,z);
    layer.add(water);
    let i=0;
    for (const [cx,cz,n] of seats(crew.length)) {
      if(!n)continue;
      const members=crew.slice(i,i+n);
      i+=n;
      const stationLayer=group(site);
      function furnish(){
        release(stationLayer);
        const r=n>=4?1.677:n===1?1.036:1.366;
        const pod=group(stationLayer,x+cx,0,z+cz);
        const jobs=members.map(a=>stateOf(a).job);
        if(!workspace(pod,r,jobs))table(pod,r);
        const twist=n===1 ? -.577 : n===3 ? 0 : cx>0 ? .197 : -.193;
        for(let j=0;j<n;j++) {
          const a=members[j],state=stateOf(a);
          const gap=n===2 ? 1.695 : n===4 ? 1.25 : 1.564;
          const angle=twist+[0,1,-1,2][j]*gap-(n===4 ? .625 : n===2 ? .847 : 0);
          const dx=-Math.sin(angle)*(r+.425), dz=-Math.cos(angle)*(r+.425);
          const ax=x+cx+dx,az=z+cz+dz;
          const station=group(pod,dx,0,dz,angle);
          desk(station,state);
          const actor=group(station,0,0,0,['blocked','approval'].includes(state.activity)?-angle*.53:0);
          const hand=angle>.36?-1:1;
          const parts=wolf(actor,a,state,hand);
          parts.head.rotation.y=-angle*.213;
          // Detach only moving joints. A real event supplies the impulse.
          const wave=parts.joints[hand===-1 && !actor.rotation.y?1:0];
          const rest=wave.rotation.x;
          const arm=group(stationLayer);
          arm.position.set(ax,0,az);
          arm.rotation.y=angle+actor.rotation.y;
          arm.add(wave);
          bake(wave,finish);
          const move={wave,rest,impulse:0};
          animations.set(a.id,move);
          const turn=angle*(actor.rotation.y ? .161 : .646)+(Math.abs(angle)<.51 ? .155 : 0);
          const focus=preset(ax-dx*.793,1.24,az-dz*.793,n===4 ? 6.813 : 5.925,23,turn);
          const agent=entity(ax,1.243,az,1.556,2.486,1.309,focus,color,
            agents.get(a.id)||previous.agents.get(a.id));
          agent.labelAnchor.position.y=2.712;
          agent.gesture=(t,mode)=>{
            if(t>.703)move.impulse=Math.sin((t-.703)/.297*Math.PI)*(mode==='send'?1.24:.984);
          };
          if(!agents.has(a.id)){
            const ring=group(layer,ax,.038,az);
            const halo=new T.Mesh(new T.RingGeometry(.682,.763,36),selection);
            halo.rotation.x=-Math.PI/2;
            ring.add(halo);
            actors.push({id:a.id,ring});
            agents.set(a.id,agent);
          }
        }
        bake(pod,finish);
        world.shadowDirty=true;
      }
      furnish();
      updates.push(()=>{if(members.some(a=>changed.has(a.id)))furnish();});
    }
    if(t.is_hub) {
      const jetty=group(g,-rx*.675,0,rz*.484,-.839);
      const you=group(jetty,0,0,2.329,.489);
      wolf(you,{id:'human'}, {activity:'still'});
      const ax=x-rx*.675-1.73,az=z+rz*.484+1.556;
      person=entity(ax,1.286,az,1.538,2.572,1.365,preset(ax,1.1,az,6.25,20),color,previous.person);
    }
    bake(g,finish);
    lighting();
  }
  function clear(){
    release(layer);
    animations.clear();
    landmarks.length=actors.length=updates.length=0;
    teams.clear();
    agents.clear();
    person=null;
  }
  function rebuild(){
    const previous={agents:new Map(agents),teams:new Map(teams),person};
    clear();
    const layout=arrangement(data);
    for(const site of layout)build(site,previous);
    for(const id of states.keys())if(!agents.has(id))states.delete(id);
    changed.clear();
    visibility();
    if(layout.length===1) camera.overview=teams.values().next().value.focus;
    else camera.overview=preset(0,0,0,layout.length===2?31:48,37);
    world.shadowDirty=true;
    dirty=false;
  }
  function key(s) {
    // Stopped rosters live in the directory and have no geometry to invalidate.
    return JSON.stringify(s.projects.flatMap(p=>p.teams.filter(t=>t.state!=='stopped')
      .map(t=>[t.id,t.is_hub,t.agents.filter(a=>a.state!=='stopped').map(a=>[a.id,a.kind])])));

  }
  let signature=key(snapshot);
  const world={
    group:root,background:new T.Color(0x155c86),
    lights:[new T.HemisphereLight(0xe3efff,0xffcccb,1.524),sun],camera,
    team:id=>teams.get(id),agent:id=>agents.get(id),human:()=>person,
    setSnapshot(s){
      const next=key(s);
      data=s;dirty=true;
      if(next!==signature) {
        signature=next;
        rebuild();
      }
    },
    setAgent(id,state){
      const prev=states.get(id);
      states.set(id,state);
      if(['work','activity','secure','job'].some(k=>prev?.[k]!==state[k])){
        changed.add(id);
        dirty=true;
      }
    },
    setTeam(){},setHour(){},
    highlight(id){hovered=id;visibility();},
    setZoom(value,id){level=value;focused=id;visibility();},
    finishEvents(){post.finish();},
    play(event){return post.play(event,reducedMotion);},
    setReducedMotion(value){reducedMotion=value;if(value)post.finish();},
    update(seconds,delta=0){
      if(firstSample && changed.size)rebuild();
      else if(dirty){
        for(const sync of updates)sync();
        dirty=false;
        changed.clear();
      }
      firstSample=false;
      for(const move of animations.values())move.impulse=0;
      const delivering=post.update(delta);
      for(const move of animations.values())move.wave.rotation.x=move.rest-(reducedMotion?0:move.impulse);
      sea.material.uniforms.time.value=reducedMotion?0:seconds;
      return delivering || !reducedMotion;
    },
    dispose(){
      post.dispose();
      clear();
      for(const res of [selection,quiet,sun.shadow,unit,solid,lagoon,proxy,sea.geometry,sea.material])res.dispose();
    }
  };
  rebuild();
  return world;
}

export function createLabel({kind}) {
  const element=document.createElement('button');
  element.type='button';
  element.className='bay-label bay-'+kind;
  const name=document.createElement('strong'), detail=document.createElement('span');
  element.append(name,detail);
  return {element,name,detail};
}
