import test from 'node:test';
import assert from 'node:assert/strict';
import {T} from './forge.js';
import {build,retainTemplates} from './index.js';

const roles=['lead','builder','security','reviewer','designer','writer','checker','reader','comms','operator','crew'];
function model(h){
  let mesh;
  h.object.traverse(o=>{if(o.isSkinnedMesh)mesh=o;});
  return mesh;
}
function frame(h){
  h.object.updateMatrixWorld(true);
  return model(h).skeleton.bones.flatMap(b=>b.matrixWorld.elements);
}

for(const role of roles)test(role+' has independent poses and reference-counted resources',()=>{
  const a=build(role,'harbor/a'),b=build(role,'harbor/b');
  const first=model(a),second=model(b);
  assert.equal(first.geometry,second.geometry);
  assert.notEqual(first.skeleton,second.skeleton);
  let released=0;
  first.geometry.addEventListener('dispose',()=>released++);
  const base=frame(b),states=[];
  for(const activity of ['working','quiet','waiting','asleep']){
    a[activity]();
    const initial=frame(a);
    assert.ok(initial.every(Number.isFinite));
    for(const other of states)assert.notDeepEqual(initial,other);
    states.push(initial);
    a.update(.62);
    assert.notDeepEqual(initial,frame(a));
    a.setReducedMotion(true);
    const held=frame(a);
    a.update(.67);
    assert.deepEqual(held,frame(a));
    a.setReducedMotion(false);
  }
  assert.deepEqual(frame(b),base);
  a.dispose();a.dispose();
  assert.equal(released,0);
  b.update(.72);
  assert.notDeepEqual(frame(b),base);
  b.dispose();
  assert.equal(released,1);
});

test('team poses fit the detail budget and do not displace the near guard',()=>{
  for(const role of roles){
    const team=build(role,'shared','team'),near=build(role,'shared','agent');
    const size=model(team).geometry.index.count/3;
    assert.ok(size<30000,role+' uses '+size+' triangles');
    if(role==='security')assert.ok(model(near).geometry.index.count/3>60000);
    for(const activity of ['quiet','waiting','asleep','working']){
      team[activity]();near[activity]();
      team.update(.27);near.update(.27);
      assert.deepEqual(frame(team),frame(near));
    }
    team.dispose();near.dispose();
  }
});

test('compact Full figures share the hero dyes and poses with fewer triangles and one draw',()=>{
  const color=new T.Color();
  for(const role of roles){
    const team=build(role,'shared','team'),compact=build(role,'shared','compact');
    try{
      const full=model(team),small=model(compact);
      assert.ok(small.geometry.index.count<full.geometry.index.count,role);
      assert.equal(small.geometry.groups.length,1,role);
      assert.equal(small.material.length,1,role);
      const dyes=new Set();
      const attr=small.geometry.getAttribute('color');
      for(const index of small.geometry.index.array)dyes.add(color.fromBufferAttribute(attr,index).getHex());
      assert.deepEqual(dyes,new Set(full.material.map(mat=>mat.color.getHex())),role);
      for(const activity of ['quiet','waiting','asleep','working']){
        team[activity]();compact[activity]();
        team.update(.27);compact.update(.27);
        assert.deepEqual(frame(team),frame(compact),role);
      }
    }finally{
      team.dispose();compact.dispose();
    }
  }
});

test('removing a role or level frees only that template while the roster remains',()=>{
  const guard=build('security','one','team'),same=build('security','two','team');
  const near=build('security','one','agent'),other=build('reader','three','team');
  const teamMesh=model(guard),nearMesh=model(near),otherMesh=model(other);
  const shared=teamMesh.material.find(mat=>nearMesh.material.includes(mat));
  assert.ok(shared);
  const paint=otherMesh.material.find(mat=>mat.color.getHex()===0x70bd61);
  let paintFreed=0,textureFreed=0;
  paint.addEventListener('dispose',()=>paintFreed++);
  paint.map.addEventListener('dispose',()=>textureFreed++);
  const released=[];
  for(const [key,target] of [['team',teamMesh.geometry],['near',nearMesh.geometry],
    ['reader',otherMesh.geometry],['shared',shared]]){
    target.addEventListener('dispose',()=>released.push(key));
  }
  guard.dispose();guard.dispose();
  assert.deepEqual(released,[]);
  same.dispose();
  assert.deepEqual(released,['team']);
  const again=build('security','four','team');
  assert.notEqual(model(again).geometry,teamMesh.geometry);
  assert.ok(model(again).material.includes(shared));
  near.dispose();
  assert.deepEqual(released,['team','near']);
  const before=frame(other);
  other.update(.1);
  assert.notDeepEqual(frame(other),before);
  other.dispose();
  assert.deepEqual(released,['team','near','reader']);
  assert.equal(paintFreed,1);
  assert.equal(textureFreed,0);
  again.dispose();
  assert.equal(textureFreed,1);
  assert.deepEqual(released,['team','near','reader','shared']);
});

test('the Full layer keeps zero-instance templates warm and releases them on disposal',()=>{
  const releaseFirst=retainTemplates(),releaseSecond=retainTemplates();
  const old=build('comms','one','compact');
  const mesh=model(old);
  let freed=0;
  mesh.geometry.addEventListener('dispose',()=>freed++);
  old.dispose();
  assert.equal(freed,0);

  const returning=build('comms','one','compact');
  assert.equal(model(returning).geometry,mesh.geometry);
  returning.dispose();
  releaseFirst();
  assert.equal(freed,0);
  releaseSecond();
  assert.equal(freed,1);
  releaseSecond();
});
