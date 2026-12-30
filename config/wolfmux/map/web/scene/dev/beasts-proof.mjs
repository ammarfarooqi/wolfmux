import assert from 'node:assert/strict';
import {join} from 'node:path';
import {pointOnCanvas} from './figures-proof.mjs';

export async function verifyBeasts(page, {output,beastFiles}) {
  const summary=page.locator('.bay-render-mode summary');
  async function mode(name) {
    await summary.click();
    await page.getByRole('group',{name:'Map detail'}).getByRole('button',{name,exact:true}).click();
  }
  async function light() {
    await page.waitForFunction(()=>{
      const sample=window.figureSample;
      return sample?.mode==='light' && sample.signals.length===0 && sample.beasts.length===0;
    });
  }
  async function models(variant) {
    await page.waitForFunction(level=>{
      const sample=window.figureSample;
      return sample?.mode==='full' && sample.beasts.length===3 &&
        sample.beasts.every(figure=>figure.variant===level && figure.alpha===1);
    },variant,{timeout:20000});
  }

  await light();
  assert.deepEqual(beastFiles,[],'Cold Light mode must request no mechanical beast modules');
  let release;
  const held=new Promise(resolve=>{release=resolve;});
  const path='**/assets/themes/coast/full/beasts.js';
  const hold=async route=>{await held;await route.abort('failed');};
  await page.route('**/assets/scene/beast-layer.js',route=>route.abort('failed'),{times:1});
  await page.route(path,hold,{times:1});
  try {
    const request=page.waitForRequest(path);
    await mode('Full');
    await request;
    await page.waitForFunction(()=>{
      const sample=window.figureSample;
      return sample?.mode==='full' && sample.signals.length===3 &&
        sample.signals.every(signal=>signal.fallback) && !sample.beasts.length;
    });
  } finally {
    release();
  }
  await models('light');
  assert.ok(beastFiles.includes('/assets/scene/beast-layer.js?retry=1'),'The adapter retries with a new URL');
  assert.ok(beastFiles.includes('/assets/themes/coast/full/beasts.js?retry=1'),'The models retry with a new URL');
  const fullRequests=beastFiles.length;
  if (output) await page.screenshot({path:join(output,'mechanical-beasts-overview.png')});

  for (const title of ['Dragon','Lion','Whale']) {
    const signal=await page.evaluate(name=>window.figureSample.signals.find(item=>item.title===name),title);
    await pointOnCanvas(page,signal.point);
    const panel=page.getByRole('region',{name:title,exact:true});
    await panel.getByText('What it means', { exact: true }).waitFor();
    await panel.getByText('Right now', { exact: true }).waitFor();
    await page.waitForFunction(name=>window.figureSample.signals.find(item=>item.title===name)?.lift>.015,title);
    await panel.getByRole('button',{name:'Close'}).click();
    await page.waitForFunction(name=>window.figureSample.signals.find(item=>item.title===name)?.lift===0,title);
  }
  await page.mouse.move(700,360);
  const samples=[];
  for (const [index,level] of ['agent','light','agent','light','agent','light','agent','light','agent','light','agent','light'].entries()) {
    await page.evaluate(()=>{window.zoomTiming=[];});
    await page.mouse.wheel(0,index%2?690:-690);
    await models(level);
    const frames=await page.evaluate(()=>{
      const timing=window.zoomTiming;
      window.zoomTiming=undefined;
      return timing;
    });
    samples.push({level,frameCount:frames.length,
      drawMs:Math.max(...frames.map(([,draw])=>draw)),
      intervalMs:Math.max(...frames.slice(1).map(([start],i)=>start-frames[i][0]))});
  }
  console.log('Zoom timing '+JSON.stringify(samples));
  await page.mouse.wheel(0,-690);
  await models('agent');
  if (output) await page.screenshot({path:join(output,'mechanical-beasts-near.png')});

  await mode('Light');
  await light();
  assert.equal(beastFiles.length,fullRequests,'Light mode makes no mechanical asset requests after switching');
  console.log('Mechanical beast proof passed: cold Light requests none; Full keeps its fallback through both chunk retries and renders both LODs; all three react to canvas clicks.');
}
