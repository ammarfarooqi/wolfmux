import assert from 'node:assert/strict';
import test from 'node:test';
import {Box3, Group, Object3D, Vector3} from '../vendor/three.module.min.js';
import {createBeastLayer} from './beast-layer.js';

function setup(loadOverride) {
  const figures = [];
  const figure = new Group();
  const fallback = new Group();
  figure.add(fallback);
  const motion = {t: 3, flight: .7};
  let onMap = true;
  let requests = 0;
  let leases = 0;
  const slot = {id: 'dragon', figure, fallback, motion, visible: () => onMap};
  function build(role, id, variant) {
    const object = new Group();
    const record = {role, id, variant, object, disposed: false};
    figures.push(record);
    return {
      object,
      setPose(pose) { record.pose = pose; },
      dispose() { object.removeFromParent(); record.disposed = true; }
    };
  }
  const layer = createBeastLayer([slot], {
    load() { requests += 1; return loadOverride ? loadOverride(build) : {build}; },
    invalidate() {},
    useEnvironment() { leases += 1; return () => { leases -= 1; }; },
    crossfade(node) { return {show(alpha) { node.visible = alpha > 0; }, restore() {}}; }
  });
  return {
    layer, figures, figure, fallback, motion, requests: () => requests, leases: () => leases,
    hide() { onMap = false; }, show() { onMap = true; }
  };
}

const flush = () => new Promise(resolve => setImmediate(resolve));

test('legacy model stays up while loading, then overview and near models share the moving root',async()=>{
  const scene=setup();
  scene.layer.update(52.5, .1, false);
  assert.equal(scene.fallback.visible,true);
  assert.equal(scene.figures.length,0);
  await flush();
  scene.layer.update(52.5,.1,false);
  assert.equal(scene.fallback.visible,true);
  scene.layer.update(52.5,.1,false);
  assert.equal(scene.fallback.visible,false);
  assert.equal(scene.requests(),1);
  assert.deepEqual(scene.layer.visible(),[{id:'dragon',variant:'light',alpha:1}]);
  const [light]=scene.figures;
  assert.equal(light.object.parent,scene.figure);
  assert.equal(light.pose,scene.motion);
  scene.layer.update(22,.09,false);
  assert.deepEqual(scene.layer.visible().map(figure=>figure.variant),['light','agent']);
  scene.layer.update(27,.09,false);
  assert.equal(light.disposed,false);
  assert.equal(light.object.visible,false);
  assert.deepEqual(scene.layer.visible(),[{id:'dragon',variant:'agent',alpha:1}]);
  scene.layer.update(29,.1,true);
  assert.deepEqual(scene.layer.visible(),[{id:'dragon',variant:'light',alpha:1}]);
  assert.equal(scene.figures.length,2,'Both levels are reused after a zoom round trip');
  scene.hide();
  scene.layer.update(29,.1,true);
  assert.equal(scene.fallback.visible,true);
  assert.equal(scene.leases(),0);
  assert.ok(scene.figures.every(figure=>!figure.disposed));
  scene.layer.dispose();
  assert.ok(scene.figures.every(figure=>figure.disposed));
});

test('the fallback survives a failed load, and invisible slots do not trigger a request',async()=>{
  const scene=setup(()=>Promise.reject(new Error('unavailable')));
  scene.hide();
  scene.layer.update(52.5,.1,true);
  await flush();
  assert.equal(scene.requests(),0);
  scene.show();
  scene.layer.update(52.5,.1,true);
  await flush();
  scene.layer.update(52.5,.1,true);
  assert.equal(scene.requests(),1);
  assert.equal(scene.fallback.visible,true);
  assert.equal(scene.leases(),0);
  scene.layer.dispose();
});

test('a failed near model keeps the overview model mounted',async()=>{
  const scene=setup(build=>({
    build(role,id,level) { return level==='light' ? build(role,id,level) : null; }
  }));
  scene.layer.update(52.5,.1,true);
  await flush();
  scene.layer.update(52.5,.1,true);
  scene.layer.update(22,.1,true);
  assert.deepEqual(scene.layer.visible(),[{id:'dragon',variant:'light',alpha:1}]);
  assert.equal(scene.fallback.visible,false);
  scene.layer.dispose();
  assert.equal(scene.fallback.visible,true);
  assert.equal(scene.leases(),0);
});

test('late load after disposal cannot attach a model or acquire an environment',async()=>{
  let settle;
  const scene=setup(build=>new Promise(resolve=>{settle=()=>resolve({build});}));
  scene.layer.update(52.5,.1,true);
  await flush();
  scene.layer.dispose();
  settle();
  await flush();
  scene.layer.update(52.5,.1,true);
  assert.equal(scene.figures.length,0);
  assert.equal(scene.leases(),0);
  assert.equal(scene.fallback.visible,true);
});

test('only one new rig is built per frame',async()=>{
  const slots=['dragon','lion','whale'].map(id=>({
    id, visible:()=>true, figure:new Group(), fallback:new Object3D(), motion:{}
  }));
  const builds=[];
  const layer=createBeastLayer(slots,{
    load:()=>({build(id,_name,variant) {
      builds.push([id,variant]);
      const object=new Group();
      return {object,setPose(){},dispose(){object.removeFromParent();}};
    }}),
    crossfade:()=>({show(){},restore(){}}),invalidate(){},useEnvironment:()=>()=>{}
  });
  layer.update(52.5,0,true);
  await flush();
  for (let i=1;i<=3;i++) {
    layer.update(52.5,0,true);
    assert.equal(builds.length,i);
  }
  for (let i=4;i<=6;i++) {
    layer.update(16,0,true);
    assert.equal(builds.length,i);
  }
  layer.update(52.5,0,true);
  layer.update(16,0,true);
  assert.equal(builds.length,6);
  layer.dispose();
});

test('transient load failures retry with increasing pauses and stop after disposal',async()=>{
  const attempts=[],delays=[];
  const timers=new Map();
  let cancelled=0;
  const layer=createBeastLayer([{
    id:'dragon',visible:()=>true,figure:new Group(),fallback:new Object3D(),
  }],{
    load(attempt) { attempts.push(attempt); return Promise.reject(Error('transient')); },
    later(fn,delay) { delays.push(delay); timers.set(delay,fn); return delay; },
    cancel(id) { cancelled+=Number(timers.delete(id)); },
    crossfade:()=>({show(){},restore(){}}),invalidate(){},useEnvironment:()=>()=>{}
  });
  layer.update(52.5,0,true);
  await flush();
  assert.deepEqual(attempts,[0]);
  for (const delay of [250,750]) {
    layer.update(52.5,0,true);
    assert.equal(delays.at(-1),delay);
    const run=timers.get(delay);
    timers.delete(delay);
    run();
    layer.update(52.5,0,true);
    await flush();
  }
  assert.deepEqual(attempts,[0,1,2]);
  assert.deepEqual(delays,[250,750,1500]);
  layer.dispose();
  assert.equal(cancelled,1);
  layer.update(52.5,0,true);
  assert.deepEqual(attempts,[0,1,2]);
});

test('mouth effect follows the new head and the flight-only proxy follows the dragon tail',async()=>{
  const figure=new Group(), fallback=new Group(), oldHead=new Group(), emitter=new Group();
  figure.add(fallback);
  fallback.add(oldHead);
  oldHead.add(emitter);
  const anchor=new Group(),tailProxy=new Object3D();
  tailProxy.matrixAutoUpdate=false;
  anchor.add(figure,tailProxy);
  const pose={flight:1};
  const object=new Group(), head=new Group(),tail=new Group();
  object.add(head,tail);
  head.rotation.y=.7;
  head.position.set(2,3,4);
  tail.rotation.z=.5;
  tail.position.set(-2,1,-5);
  const bounds=new Box3(new Vector3(-1,-.2,-.4),new Vector3(1,.6,.4));
  const layer=createBeastLayer([{
    id:'dragon',figure,fallback,visible:()=>true,motion:pose,tailProxy,
    mouth:{emitter,head:oldHead,offset:[0,.1,.3]}
  }],{
    load:()=>({build:()=>({object,parts:{head,tail},setPose(){},
      boundsFor:()=>bounds,dispose(){object.removeFromParent();}})}),
    crossfade:()=>({show(){},restore(){}}), invalidate(){},useEnvironment:()=>()=>{}
  });
  layer.update(52.5,1,true);
  await flush();
  layer.update(52.5,1,true);
  assert.equal(emitter.parent,figure);
  const mouth=head.localToWorld(new Vector3(0,.1,.3));
  assert.ok(emitter.getWorldPosition(new Vector3()).distanceTo(mouth)<1e-6);
  assert.equal(tailProxy.visible,true);
  const boundCenter=tail.localToWorld(bounds.getCenter(new Vector3()));
  assert.ok(tailProxy.getWorldPosition(new Vector3()).distanceTo(boundCenter)<1e-6);
  pose.flight=0;
  layer.update(52.5,1,true);
  assert.equal(tailProxy.visible,false);
  layer.dispose();
  assert.equal(emitter.parent,oldHead);
  assert.deepEqual(emitter.position.toArray(),[0,0,0]);
});
