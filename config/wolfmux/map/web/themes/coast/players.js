import * as T from '../../vendor/three.module.min.js';
import { bake, group } from './forms.js';
import { castMember, appearance } from './cast.js';
import { implement } from './jobs.js';
import { perform } from './performance.js';

// A prototype owns the welded geometry. Each copy has a private pose,
// including the root bone, so two people in the same suit can move apart.
export function players(material) {
  const prototypes=new Map(),tools=new Map();
  function create(parent,id,state,angle,work,seat,stationHeading=angle) {
    const job=state.job||'crew';
    const dimmed=job==='checker'&&state.activity==='asleep';
    const {key:appearanceKey,size,seed}=appearance(job,id);
    const key=dimmed?appearanceKey+'/landed':appearanceKey;
    if(!prototypes.has(key)) {
      const {root,joints}=castMember(null,job,id,dimmed);
      root.scale.setScalar(1);
      const mesh=bake(root,material,Object.values(joints));
      mesh.geometry.computeBoundingBox();
      mesh.geometry.userData.sharedCast=true;
      prototypes.set(key,{root,names:Object.keys(joints),mesh});
    }
    const prototype=prototypes.get(key);
    const root=prototype.root.clone(true);
    const bones=[];
    let mesh;
    root.traverse(o=>{
      if(o.userData.rigid!==undefined)bones[o.userData.rigid]=o;
      if(o.isSkinnedMesh)mesh=o;
    });
    mesh.bind(new T.Skeleton(bones,prototype.mesh.skeleton.boneInverses),prototype.mesh.bindMatrix);
    // The shadow renderer can reuse the same skeleton version in its next
    // colour pass. A copied material must never make a copied pose stale.
    let version;
    mesh.onBeforeRender=()=>{
      const {boneTexture}=mesh.skeleton;
      if(boneTexture && boneTexture.version===version)mesh.skeleton.update();
    };
    mesh.onAfterRender=()=>{version=mesh.skeleton.boneTexture?.version;};
    const joints=Object.fromEntries(prototype.names.map((k,i)=>[k,bones[i+1]]));
    parent.add(root);
    root.scale.setScalar(size);
    // The mechanic works side-on so the wrench clears the ears and table.
    root.rotation.y=job==='operator'?angle*.41:angle;
    if(state.instrument) {
      const kind=state.instrument;
      if(!tools.has(kind)){
        const sample=group();
        implement(sample,kind,1);
        const {geometry}=bake(sample,material);
        geometry.userData.sharedCast=true;
        tools.set(kind,geometry);
      }
      const tool=new T.Mesh(tools.get(kind),material);
      tool.castShadow=true;
      attach(job,joints,tool);
    }
    const motion=perform({root,joints,job,seed,state,work,seat,stationHeading});
    // A signature gets a clean base pose each frame, even if a letter
    // arrives while the character is already performing.
    const beat=motion.update;
    let lastTime=0;
    motion.job=job;
    motion.resetSolo=()=>{motion.solo=null;beat(lastTime,false);};
    motion.update=(seconds,still)=>{
      lastTime=seconds;
      if(motion.solo)motion.impulse=0;
      beat(seconds,still);
      if(!still)motion.solo?.(root,joints);
    };
    const {max,min}=mesh.geometry.boundingBox;
    // Keep labels above tall crests and the pick area close to the torso.
    const height=max.y*size*(state.activity==='asleep'?.8:1);
    const width=Math.max(1.386,Math.min(2.394,(max.x-min.x)*size*.91));
    return {motion,height,width};
  }
  function dispose() {
    for(const {mesh} of prototypes.values()){
      mesh.skeleton.dispose();
      mesh.geometry.dispose();
    }
    for(const geometry of tools.values())geometry.dispose();
    prototypes.clear();
    tools.clear();
  }
  return {create,dispose};
}

// Attachment points are local to each moving limb. The scanner, shell and
// drone use mounts in place of hands. Keep the operator's wrench free.
function attach(job,j,tool) {
  const sockets={
    lead:['arm-1',.006,-.427,.36],builder:['wrist-1',-.276,-.578,.08],
    designer:['arm1,0',1.013,.173,.283],reviewer:['arm-1',-.129,-.726,.215],
    checker:['body',.466,-.473,.206],security:['arm-1',-.188,-.191,.551],
    reader:['shell',.476,.661,.378],writer:['arm-1',-.11,-.104,.18],
    comms:['arm1',.151,-.179,.288],operator:['arm1',.773,-.136,.563],
    crew:['arm1',.111,-.369,.161]
  };
  const [joint,x,y,z]=sockets[job]||sockets.crew;
  const mount=group(j[joint],x,y,z);
  mount.add(tool);
  mount.rotation.z=-j[joint].rotation.z;
  mount.rotation.y=-.71;
  mount.scale.setScalar(1.139);
  if(job==='designer')j['brush1,0'].scale.setScalar(.001);
}
