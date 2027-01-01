import * as T from '../vendor/three.module.min.js';
import { bake, group, hash } from './coast/forms.js';
import { postOffice } from './coast/post.js';
import { breeze, gulls, island, landmark, ocean } from './coast/bay.js';
import { figurePose, roleJob } from '../scene/activity.js';
import { crossfade } from '../scene/hero-layer.js';
import { needsHuman } from '../ui/commands.mjs';
import { stepTool } from './coast/jobs.js';
import { animateCrew } from './coast/motion.js';
import { workspace } from './coast/workspaces.js';
import { stationOffset } from './coast/poses.js';
import { lightPlayers } from './coast/light-players.js';
import { station as workplace } from './coast/stations.js';
import { dragon } from './coast/guardian.js';
import { whale } from './coast/whale.js';
import { lion } from './coast/lion.js';
import { signatures } from './coast/signatures.js';
import { moveClock } from './coast/moves.js';
import { table, wolf } from './coast/crew.js';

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
function seatedAgents(team) {
  // The startup registry supplies islands and leads before the live roster arrives.
  return team.agents.filter((agent) => agent.state !== 'stopped' &&
    (team.state !== null || agent.state !== null || agent.kind === 'lead'));
}

function arrangement(snapshot) {
  const list=snapshot.projects.flatMap(p=>p.teams).filter(t=>t.state!=='stopped').map(t=>{
    const crew=seatedAgents(t).sort((a,b)=>Number(b.kind==='lead')-Number(a.kind==='lead') || hash(a.id)-hash(b.id));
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
export async function loadCast(mode) {
  return mode==='light' ? lightPlayers : (await import('./coast/players.js')).players;
}
export function loadHeroes(attempt = 0) {
  return attempt ? import('./coast/full/index.js?retry=' + attempt) : import('./coast/full/index.js');
}
export function createWorld(snapshot,{reducedMotion=false, castFactory, quality='full',
  invalidate=()=>{}, useHeroEnvironment=()=>()=>{}, scenery=2, sea:seaColor,
  loadBeasts=(attempt)=>attempt?import('./coast/full/beasts.js?retry='+attempt):import('./coast/full/beasts.js')}={}) {
  const light=quality==='light';
  const root=group(), sea=ocean(seaColor), layer=group(root);
  root.add(sea);
  const solid=new T.MeshLambertMaterial({vertexColors:true});
  const birds=light||scenery<2?null:gulls(root,solid),cast=castFactory(solid);
  const heroSeats=new Map();
  const effects=light?null:group(root),animals=light?null:group(root);
  const bright=light?null:new T.MeshBasicMaterial({vertexColors:true});
  const clock=moveClock(),still=()=>reducedMotion;
  const guardian=animals&&dragon(animals,solid,bright,clock,still);
  const dancer=animals&&whale(animals,solid,bright,clock,still);
  const king=animals&&lion(animals,solid,bright,clock,still);
  const lagoon=new T.MeshBasicMaterial({transparent:true,vertexColors:true,side:T.DoubleSide,depthWrite:false,forceSinglePass:light});
  const selection=new T.MeshBasicMaterial({color:0xffff9d});
  const proxy=new T.MeshBasicMaterial({visible:false});
  const unit=new T.BoxGeometry();
  const signals=animals?[
    ['dragon','Dragon','Flies to a team that is blocked or waits for you, and breathes fire there until it is solved.',guardian],
    ['lion','Lion','Roars when the CTO lead sends a task or message.',king],
    ['whale','Whale','Dances when a task is accepted.',dancer],
  ].map(([id,title,caption,{pickMesh,figure,anchor,motion,mouth}])=>{
    const box=new T.Mesh(unit,proxy);
    const {geometry}=pickMesh;
    geometry.computeBoundingBox();
    const bounds=geometry.boundingBox.clone().expandByScalar(.22);
    bounds.getCenter(box.position);
    bounds.getSize(box.scale);
    anchor.add(box);
    const tailProxy=id==='dragon'?new T.Mesh(unit,proxy):null;
    if(tailProxy){
      tailProxy.visible=false;
      tailProxy.matrixAutoUpdate=false;
      anchor.add(tailProxy);
    }
    const labelAnchor=group(anchor,box.position.x,bounds.max.y+.2,box.position.z);
    return {id,title,caption,object:box,labelAnchor,figure,tailProxy,mouth,fallback:pickMesh,motion,visible(){
      for(let item=anchor;item;item=item.parent)if(!item.visible)return false;
      return true;
    }};
  }):[];
  const retryDelays=[250,750,1500];
  let beasts, beastLayerPending, beastLayerRetry, beastLayerAttempt=0, disposed=false;
  function updateBeasts(span,delta,reduced) {
    if (!animals || disposed) return;
    if (beasts) {
      beasts.update(span,delta,reduced);
      return;
    }
    if (!signals.some(signal=>signal.visible()) || beastLayerPending ||
      beastLayerRetry!==undefined || beastLayerAttempt>retryDelays.length) return;
    const attempt=beastLayerAttempt++;
    const load=attempt?import('../scene/beast-layer.js?retry='+attempt):import('../scene/beast-layer.js');
    beastLayerPending=load.then(({createBeastLayer})=>{
      if (disposed) return;
      beasts=createBeastLayer(signals,{
        load:loadBeasts,invalidate,useEnvironment:useHeroEnvironment,crossfade,
      });
      invalidate();
    },()=>{
      if(disposed || attempt===retryDelays.length)return;
      beastLayerRetry=setTimeout(()=>{
        beastLayerRetry=undefined;
        if(!disposed)invalidate();
      },retryDelays[attempt]);
    }).finally(()=>{beastLayerPending=undefined;});
  }
  const sun=prepareSun(47);
  if(light)sun.castShadow=false;
  const teams=new Map(), agents=new Map(), states=new Map();
  const animations=new Map(), landmarks=[], actors=[], updates=[], changed=new Set();
  const post=postOffice(root,id=>id==='human'?person:agents.get(id),()=>level);
  const quiet=solid.clone();
  quiet.color.set(0xc1d8e5);
  let level='machine', hovered=null, focused=null, detailEffectsReduced=false;
  function visibility() {
    if(animals)animals.visible=level!=='agent';
    if(birds)birds.flock.visible=level==='machine' && !detailEffectsReduced;
    if(effects)effects.visible=!detailEffectsReduced;
    for(const entry of landmarks){entry.tower.visible=level==='machine' || level==='team' && entry.id===focused;entry.trees.visible=scenery>0 && entry.tower.visible;}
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
    node.traverse(o=>{if(o.geometry && o.geometry!==unit && !o.geometry.userData.sharedCast)o.geometry.dispose();o.skeleton?.dispose();});
    node.clear();
  }
  function stateOf(a){
    const state=states.get(a.id);
    const job=roleJob(a) ?? 'crew';
    if(!state)return {activity:'unknown',job};
    return light || state.job===job ? state : {...state,job};
  }
  // Keep pick proxies and anchors stable. State changes replace the geometry
  // of a single shared table, while activity lights update independently.
  function build({t,crew,rx,rz,x,z,idx,color},previous) {
    const team=entity(x,-.764,z,rx*1.86,1.48,rz*1.86,preset(x,t.is_hub?1.94:1.066,z,Math.max(rx*1.891,rz*1.656+4.728,t.is_hub?16.15:13.8),36),color,previous.teams.get(t.id));
    team.labelAnchor.position.set(x,-1.602,z+rz*1.114);
    teams.set(t.id,team);
    const site=group(layer), g=group(site,x,0,z), trees=group(site,x,0,z), tower=group(site,x,0,z);
    const wind=breeze(t.id);
    const shelf=island(g,rx,rz,t.id,idx,t.is_hub,seats(crew.length),trees,wind.stems,light);
    let finish=solid, lastLight;
    if(!light)bake(trees,solid,wind.stems);
    landmarks.push({trees,tower,id:t.id,wind});
    function lighting(){
      const urgent=data.trouble.some(i=>i.team===t.id && needsHuman(i));
      const busy=crew.some(a=>states.get(a.id)?.activity==='working');
      const tone=urgent?'urgent':busy?'busy':'quiet';
      if(tone===lastLight)return;
      lastLight=tone;
      finish=busy||urgent?solid:quiet;
      release(tower);
      const center=landmark(tower,rx,rz,color,idx,t.is_hub,urgent,busy,wind.resetTower());
      team.warning=center && new T.Box3().setFromCenterAndSize(center,new T.Vector3(2.3,2.3,1.7));
      bake(tower,finish,light?[]:wind.towerJoints());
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
      const firstSeat=i;
      const members=crew.slice(firstSeat,firstSeat+n);
      i+=n;
      const stationLayer=group(site);
      function furnish(){
        release(stationLayer);
        const r=n>=4?1.677:n===1?1.036:1.366;
        const pod=group(stationLayer,x+cx,0,z+cz),rig=[];
        const jobs=members.map(a=>stateOf(a).job);
        if(light||!workspace(pod,r,jobs))table(pod,r);
        const twist=n===1 ? -.577 : n===3 ? 0 : cx>0 ? .197 : -.193;
        for(let j=0;j<n;j++) {
          const a=members[j],state=stateOf(a);
          const gap=n===2 ? 1.695 : n===4 ? 1.25 : 1.564;
          const angle=twist+[0,1,-1,2][j]*gap-(n===4 ? .625 : n===2 ? .847 : 0);
          const dx=-Math.sin(angle)*(r+.772), dz=-Math.cos(angle)*(r+.772);
          const ax=x+cx+dx,az=z+cz+dz;
          const station=group(pod,dx,0,dz,angle);
          const surface=light?null:workplace(station,state,angle,rig);
          const distance=light?0:stationOffset(state);
          const sx=ax+Math.sin(angle)*distance;
          const sz=az+Math.cos(angle)*distance;
          const lift=!light&&state.job==='checker'&&state.activity==='waiting'?1.07:0;
          const actor=group(stationLayer,sx,lift,sz);
          const turn=angle*.531;
          const {motion,height,width}=cast.create(actor,a.id,state,turn,surface,firstSeat+j,angle);
          animations.set(a.id,motion);
          const focus=preset(ax-dx*.793,1.24,az-dz*.793,n===4 ? 6.813 : 5.925,23,turn);
          const pickHeight=light?height:Math.max(height,3.12);
          const pickWidth=light?width:Math.max(width,1.8);
          const agent=entity(sx,pickHeight/2+lift,sz,pickWidth,pickHeight,1.309,focus,color,
            agents.get(a.id)||previous.agents.get(a.id));
          agent.figure=actor;
          const warning=['approval','blocked'].includes(state.attention||state.activity);
          const labelHeight=Math.max(pickHeight+.29+lift,warning?3.298:2.434);
          agent.labelAnchor.position.y=labelHeight;
          if(!light)heroSeats.set(a.id,{
            id:a.id, role:state.job, pose:state.activity, attention:state.attention, figure:actor, heading:angle, team:t.id,
            pick:state.job==='checker'?{entity:agent,pickHeight:pickHeight/2+lift,labelHeight}:null,
          });
          agent.gesture=motion.gesture;
          agent.warning=warning
            ? new T.Box3().setFromCenterAndSize(new T.Vector3(ax+.684,2.794,az),new T.Vector3(1.13,1.13,1.13))
            : null;
          if(!agents.has(a.id)){
            const ring=group(layer,sx,.038,sz);
            const halo=new T.Mesh(new T.RingGeometry(.682,.763,36),selection);
            halo.rotation.x=-Math.PI/2;
            ring.add(halo);
            agent.ring=ring;
            actors.push({id:a.id,ring});
            agents.set(a.id,agent);
          } else {
            agent.ring.position.set(sx,.038,sz);
          }
        }
        bake(pod,finish,rig);
        world.shadowDirty=true;
      }
      furnish();
      updates.push(()=>{if(members.some(a=>changed.has(a.id)))furnish();});
    }
    if(t.is_hub) {
      const jetty=group(site,x-rx*.675,0,z+rz*.484,-.839),rig=[];
      const you=group(jetty,0,0,2.329,.489);
      const neutral={job:'crew',activity:'unknown'};
      const move=light ? cast.create(you,'human',{...neutral,job:'human'},0).motion
        : animateCrew('human',neutral,wolf(you,{id:'human'},neutral),null,rig);
      animations.set('human',move);
      bake(jetty,finish,rig);
      const ax=x-rx*.675-1.73,az=z+rz*.484+1.556;
      person=entity(ax,1.286,az,1.538,2.572,1.365,preset(ax,1.1,az,6.25,20),color,previous.person);
      person.figure=jetty;
      person.gesture=move.gesture;
    }
    bake(g,finish);
    lighting();
  }
  function clear(){
    release(layer);
    animations.clear();
    heroSeats.clear();
    landmarks.length=actors.length=updates.length=0;
    teams.clear();
    agents.clear();
    person=null;
  }
  function rebuild(relocate=true){
    const previous={agents:new Map(agents),teams:new Map(teams),person};
    clear();
    const layout=arrangement(data);
    if(relocate){
      clock.cancel();
      for(const actor of [guardian,dancer,king])actor?.layout(layout);
    }
    for(const site of layout)build(site,previous);
    for(const id of states.keys())if(!agents.has(id))states.delete(id);
    changed.clear();
    visibility();
    if(layout.length===1) camera.overview=teams.values().next().value.focus;
    else if(layout.length===2)camera.overview=preset(0,0,0,31);
    // Leave a lane beneath the southern labels for three lines of activity.
    else camera.overview=preset(0,-2.45,0,52.5);
    world.shadowDirty=true;
    dirty=false;
  }
  function key(s) {
    // Stopped rosters live in the directory and have no geometry to invalidate.
    return JSON.stringify(s.projects.flatMap(p=>p.teams.filter(t=>t.state!=='stopped')
      .map(t=>[t.id,t.is_hub,seatedAgents(t).map(a=>[a.id,a.kind,a.role])])));

  }
  let signature=key(snapshot);
  const world={
    group:root,heroSeats,signals,background:new T.Color(0x155c86),
    lights:[new T.HemisphereLight(0xe3efff,0xffcccb,1.524),sun],camera,
    team:id=>teams.get(id),agent:id=>agents.get(id),human:()=>person,
    updateBeasts,
    visibleBeasts(){return beasts?.visible()??[];},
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
      state={...state,activity:figurePose(state)};
      state.instrument=stepTool(state);
      states.set(id,state);
      if(['work','activity','attention','secure','job','instrument'].some(k=>prev?.[k]!==state[k])){
        changed.add(id);
        dirty=true;
      }
    },
    setTeam(){},setHour(){},
    highlight(id){hovered=id;visibility();},
    setZoom(value,id){level=value;focused=id;visibility();},
    setDetailEffectsReduced(value){detailEffectsReduced=value;visibility();},
    warningBounds(){
      const boxes=[];
      for(const [id,team] of teams)if(team.warning &&
        (level==='machine'||(level==='team' && focused===id)))boxes.push(team.warning);
      for(const agent of agents.values())if(agent.warning)boxes.push(agent.warning);
      return boxes;
    },
    moves:light?{}:{
      ...signatures(effects,bright,clock,still,animations,states),
      dragonFire:guardian.dragonFire,dragonRest:guardian.dragonRest,
      whaleDance:dancer.whaleDance,lionRoar:king.lionRoar
    },
    finishEvents(){post.finish();clock.cancel();},
    play(event){return post.play(event,reducedMotion);},
    setReducedMotion(value){reducedMotion=value;if(value)world.finishEvents();},
    update(seconds,delta=0){
      if(firstSample && changed.size)rebuild(false);
      else if(dirty){
        for(const sync of updates)sync();
        dirty=false;
        changed.clear();
      }
      firstSample=false;
      for(const move of animations.values())move.impulse=0;
      const delivering=post.update(delta);
      clock.update(delta);
      for(const move of animations.values())move.update(seconds,reducedMotion);
      const time=reducedMotion?0:seconds;
      sea.material.uniforms.time.value=time;
      if(!light)for(const entry of landmarks)if(entry.trees.visible)entry.wind.update(time);
      guardian?.animate(time);
      dancer?.animate(time,delta);
      king?.animate(time);
      if(birds?.flock.visible)birds.update(time);
      return delivering || !reducedMotion;
    },
    dispose(){
      disposed=true;
      clearTimeout(beastLayerRetry);
      clock.cancel();
      beasts?.dispose();
      if(animals)release(animals);
      if(effects)release(effects);
      bright?.dispose();
      post.dispose();
      cast.dispose();
      if(birds)release(birds.flock);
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
