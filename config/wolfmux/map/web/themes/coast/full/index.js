import {crew} from './crew.js';
import {operator} from './operator.js';
import {comms} from './comms.js';
import {reader} from './reader.js';
import {checker} from './checker.js';
import {writer} from './writer.js';
import {designer} from './designer.js';
import {reviewer} from './owl.js';
import {security,teamGuard} from './guard.js';
import {builder} from './builder.js';
// Imported only by the close-up view. The host owns the environment target,
// while each model owns its pose and shares geometry until the last release.
import {T,compact,group} from './forge.js';
import {compactFinish,palette,random} from './finish.js';
import {captain} from './captain.js';

export {studio as environment} from './finish.js';
const models={lead:captain,builder,security,reviewer,designer,writer,checker,reader,comms,operator,crew};
const compactModels=Object.fromEntries(Object.entries(models).map(([role,model])=>[
  role,{...model,create:compact(materials=>{
    const result=model.create({...materials,compact:true});
    const source=result.object.material;
    compactFinish(result.object);
    releaseDyes(source,materials);
    return result;
  },.35)},
]));
const templates=new Map();
let materials;
let retainingLayers=0;

function prototypeFor(model){
  if(templates.has(model))return templates.get(model);
  materials??=palette();
  const {root,object}=model.create(materials);
  // Intermediate modelling frames have been baked into the mesh. Preserve
  // only the joint chains and frames that still carry a bone.
  function trim(node){
    for(const child of [...node.children]){
      trim(child);
      if(!child.isBone&&!child.isMesh&&!child.children.length)child.removeFromParent();
    }
  }
  trim(root);
  const prototype={root,object,refs:0};
  templates.set(model,prototype);
  return prototype;
}
function releaseDyes(source,paletteMaterials){
  const used=new Set(Object.values(paletteMaterials).flat());
  for(const mat of new Set(source))if(!used.has(mat))mat.dispose();
}
function disposeTemplate(model,sample){
  templates.delete(model);
  const {object}=sample;
  object.geometry.dispose();
  object.skeleton.dispose();
  releaseDyes(object.material,materials);
  disposeUnusedPalette();
}

function disposeUnusedPalette(){
  if(templates.size||!materials)return;
  // Each dye belongs to one template. Its textures belong to the shared palette.
  const used=new Set(Object.values(materials).flat());
  const maps=new Set();
  for(const mat of used)if(mat.isMaterial){
    if(mat.map)maps.add(mat.map);
    if(mat.normalMap)maps.add(mat.normalMap);
    mat.dispose();
  }
  for(const map of maps)map.dispose();
  materials=null;
}

export function retainTemplates(){
  retainingLayers++;
  let released=false;
  return ()=>{
    if(released)return;
    released=true;
    if(--retainingLayers)return;
    for(const [model,sample] of templates){
      if(!sample.refs)disposeTemplate(model,sample);
    }
    disposeUnusedPalette();
  };
}

function seed(id){
  let n=2166136261;
  for(const c of String(id))n=Math.imul(n^c.codePointAt(0),16777619);
  n=Math.imul(n^(n>>>16),0x7feb352d);
  return n^(n>>>15);
}

export function build(role,id=role,level='agent'){
  const model=level==='compact'?compactModels[role]:role==='security'&&level==='team'?teamGuard:models[role];
  if(!model)return null;
  const sample=prototypeFor(model);
  const object=group(),root=sample.root.clone(),bones={};
  let mesh;
  root.traverse(o=>{
    if(o.isBone)bones[o.name]=o;
    if(o.isSkinnedMesh)mesh=o;
  });
  const bind=sample.object.skeleton;
  mesh.bind(new T.Skeleton(bind.bones.map(b=>bones[b.name]),bind.boneInverses),sample.object.bindMatrix);
  object.add(root);
  root.scale.setScalar(3/model.height);
  const dice=random(seed(id)),rate=.846+dice()*.318,offset=dice()*47;
  const inputs={t:0,breath:0,action:0,follow:0,sway:0,tap:0,direction:1,choice:0,still:true};
  let state='quiet',clock=0,disposed=false,reduced=false;
  const joints=Object.values(bones);
  const rest=joints.map(b=>[b.position.clone(),b.rotation.clone(),b.scale.clone()]);
  function draw(still){
    for(let i=0;i<joints.length;i++){
      const b=joints[i],r=rest[i];
      b.position.copy(r[0]);b.rotation.copy(r[1]);b.scale.copy(r[2]);
    }
    motion(inputs,clock*rate+offset,state,still);
    model.pose(bones,state,inputs);
  }
  function set(value){
    if(disposed||value===state)return;
    state=value;
    draw(true);
  }
  sample.refs++;
  draw(true);
  return {object,
    working:()=>set('working'),waiting:()=>set('waiting'),
    quiet:()=>set('quiet'),asleep:()=>set('asleep'),
    setReducedMotion(value){if(!disposed){reduced=!!value;draw(reduced);}},
    update(dt){
      if(disposed||reduced||!(dt>0))return;
      clock+=dt;draw(false);
    },
    dispose(){
      if(disposed)return;
      disposed=true;
      object.removeFromParent();
      mesh.skeleton.dispose();
      if(--sample.refs===0&&!retainingLayers)disposeTemplate(model,sample);
    }
  };
}

const ease=t=>(t=Math.max(0,Math.min(1,t)),t*t*(3-2*t));
function reach(t){
  const r=(a,b)=>ease((t-a)/(b-a));
  return -.14*r(.014,.126)+1.196*r(.126,.398)-.056*r(.398,.486)
    -1.04*r(.58,.892)+.04*r(.892,1);
}
function motion(m,time,state,still){
  const t=still?0:time;
  const beat=t*(state==='working'?.668:state==='waiting'?.538:.282)+.103*Math.sin(.937*t);
  const n=Math.floor(beat),u=beat-n;
  const phase=t*(state==='asleep'?1.288:2.164)+.284*Math.sin(1.014*t);
  m.still=still;
  m.t=t;m.breath=Math.sin(phase);
  m.sway=Math.sin(t*1.182+.228*Math.sin(t*1.567));
  m.action=reach(u);m.follow=reach((u-.141)/.859);
  m.tap=reach(u*2.7)+.762*reach(u*2.7-1.28);
  m.direction=n%2?1:-1;
  m.choice=(n+Math.floor(n/5))%4;
}
