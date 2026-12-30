import assert from 'node:assert/strict';
import test from 'node:test';
import {T} from './forge.js';
import {build} from './beasts.js';

const requirements={
  dragon:['body','neck','head','jaw','eyeLeft','eyeRight','tail','wingLeft','wingRight','coreGlow'],
  lion:['body','neck','head','jaw','eyeLeft','eyeRight','tail','coreGlowLeft','coreGlowRight'],
  whale:['body','head','jaw','eyeLeft','eyeRight','tail','fluke','finLeft','finRight','coreGlowLeft','coreGlowRight']
};

function skin(figure) {
  let result;
  figure.object.traverse(node => {if (node.isSkinnedMesh) result=node;});
  assert.ok(result);
  return result;
}

function bounds(figure) {
  figure.object.updateMatrixWorld(true);
  return new T.Box3().setFromObject(figure.object,true);
}

function transforms(figure) {
  return Object.values(figure.parts).map(part=>[
    ...part.position,...part.quaternion,...part.scale
  ]);
}

for (const [role,joints] of Object.entries(requirements)) {
  test(role+' keeps separate pivots and a light silhouette in budget',()=>{
    const full=build(role,role);
    const light=build(role,role,'light');
    try {
      const fullSkin=skin(full),lightSkin=skin(light);
      const fullTriangles=fullSkin.geometry.index.count/3;
      const lightTriangles=lightSkin.geometry.index.count/3;
      assert.ok(fullTriangles<=23000,role+' Full triangles '+fullTriangles);
      assert.ok(lightTriangles<fullTriangles*.72,role+' light triangles '+lightTriangles);
      for (const figure of [full,light]) {
        assert.deepEqual(Object.keys(figure.parts).sort(),[...joints, ...(role==='lion'?['chassis']:[])].sort());
        joints.forEach(name=>assert.ok(figure.parts[name].isBone,name));
        const geometry=skin(figure).geometry;
        assert.ok(geometry.attributes.position.array.every(Number.isFinite));
        assert.ok(geometry.attributes.normal.array.every(Number.isFinite));
      }
      const detailed=bounds(full).getSize(new T.Vector3());
      const simple=bounds(light).getSize(new T.Vector3());
      for (const axis of ['x','y','z']) {
        assert.ok(Math.abs(detailed[axis]-simple[axis])<.20,role+' changed '+axis+' extent at far zoom');
      }
    } finally {
      full.dispose();
      light.dispose();
    }
  });
}

test('the approved dragon and lion retain every Full triangle',()=>{
  for (const [role,count] of [['dragon',16892],['lion',22724]]) {
    const figure=build(role);
    try { assert.equal(skin(figure).geometry.index.count/3,count); }
    finally { figure.dispose(); }
  }
});

test('instances share geometry, own their poses and release only the last reference',()=>{
  const first=build('dragon','first');
  const second=build('dragon','second');
  const whale=build('whale');
  const body=new T.Group();
  body.add(first.object,second.object,whale.object);
  const a=skin(first),b=skin(second),c=skin(whale);
  const metalMap=a.material.find(material=>material.normalMap).normalMap;
  let released=0,mapReleases=0;
  a.geometry.addEventListener('dispose',()=>released++);
  metalMap.addEventListener('dispose',()=>mapReleases++);
  try {
    assert.equal(a.geometry,b.geometry);
    assert.notEqual(a.skeleton,b.skeleton);
    assert.notEqual(a.skeleton,c.skeleton);
    assert.notEqual(first.parts.head,second.parts.head);
    const before=transforms(second);
    first.setPose({t:1.1,breath:.73,flight:.84,resting:false});
    assert.ok(Math.abs(first.parts.jaw.rotation.x-.626*.73)<1e-6);
    assert.notEqual(first.parts.wingLeft.rotation.z,0);
    assert.deepEqual(transforms(second),before);
    first.dispose();
    first.dispose();
    assert.equal(first.object.parent,null);
    assert.equal(released,0);
    second.dispose();
    assert.equal(released,1);
    assert.equal(mapReleases,0);
    whale.dispose();
    assert.equal(mapReleases,1);
  } finally {
    first.dispose();
    second.dispose();
    whale.dispose();
  }
});

test('state controls preserve host placement and stop movement under reduced motion',()=>{
  assert.equal(build('unknown'),null);
  for (const role of Object.keys(requirements)) {
    const figure=build(role);
    figure.object.position.set(9,2,-3);
    try {
      const quiet=transforms(figure);
      figure.working();
      const working=transforms(figure);
      assert.notDeepEqual(working,quiet);
      figure.update(.27);
      const animated=transforms(figure);
      assert.notDeepEqual(animated,working);
      figure.working();
      assert.deepEqual(transforms(figure),animated);
      figure.setReducedMotion(true);
      const stopped=transforms(figure);
      figure.update(1);
      assert.deepEqual(transforms(figure),stopped);
      figure.quiet();
      assert.deepEqual(transforms(figure),quiet);
      assert.deepEqual(figure.object.position.toArray(),[9,2,-3]);
    } finally {
      figure.dispose();
    }
  }
});

test('host can sample a roar and a breach without accumulating transforms',()=>{
  const lion=build('lion'), whale=build('whale');
  try {
    const roar={t:.7,roar:.86},breach={t:1.1,dance:.57};
    lion.setPose(roar);
    whale.setPose(breach);
    const a=transforms(lion),b=transforms(whale);
    assert.ok(lion.parts.jaw.rotation.x>.8);
    assert.ok(Math.abs(whale.parts.body.rotation.x)>Math.PI/2);
    assert.notEqual(whale.parts.tail.rotation.z,whale.parts.fluke.rotation.z);
    lion.setPose({roar:0}); whale.setPose({dance:0});
    lion.setPose(roar); whale.setPose(breach);
    assert.deepEqual(transforms(lion),a);
    assert.deepEqual(transforms(whale),b);
  } finally {
    lion.dispose(); whale.dispose();
  }
});

test('waiting changes each silhouette and sleep only dims one instance',()=>{
  for (const role of Object.keys(requirements)) {
    const figure=build(role), neighbor=build(role);
    const look=role==='dragon'?figure.parts.head:role==='lion'?figure.parts.neck:figure.parts.body;
    try {
      const quiet=look.quaternion.clone();
      figure.waiting();
      assert.ok(quiet.angleTo(look.quaternion)>.27,role+' waiting should change its silhouette');
      const awaiting=look.quaternion.clone();
      const own=skin(figure).material.filter(mat=>mat.userData.beastLight);
      const other=skin(neighbor).material.filter(mat=>mat.userData.beastLight);
      assert.ok(own.some(mat=>mat.userData.beastLight==='eye'));
      assert.ok(own.some(mat=>mat.userData.beastLight==='core'));
      const initial=own.map(mat=>mat.emissiveIntensity);
      figure.asleep();
      assert.ok(awaiting.angleTo(look.quaternion)>.27,role+' sleeping differs from waiting');
      own.forEach((mat,index)=>{
        const dim=mat.userData.beastLight==='eye'?0:.14*initial[index];
        assert.equal(mat.emissiveIntensity,dim);
      });
      assert.deepEqual(other.map(mat=>mat.emissiveIntensity),initial);
      figure.quiet();
      assert.deepEqual(own.map(mat=>mat.emissiveIntensity),initial);
    } finally {
      figure.dispose();
      neighbor.dispose();
    }
  }
});
