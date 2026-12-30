import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdir, readFile, writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const [mode, playwrightPath, outputArg = '.preview/t735'] = process.argv.slice(2);
if (!['compare','whale','poses'].includes(mode) || !playwrightPath) {
  throw Error('Usage: node tools/map-beasts-proof/render.mjs <compare|whale|poses> <playwright/index.mjs> [output]');
}
const {chromium} = await import(pathToFileURL(resolve(playwrightPath)));
const output = resolve(outputArg);
await mkdir(output,{recursive:true});
const full = 'config/wolfmux/map/web/themes/coast/full/';
const coast = 'config/wolfmux/map/web/themes/coast/';
const study = '467e572:tools/map-beasts/beasts.js';
const modules = {
  '/reference.js': execFileSync('git',['show',study]),
  ...Object.fromEntries(['forge.js','finish.js'].map(file => ['/'+full+file,execFileSync('git',['show','6672d60:'+full+file])])),
  ...Object.fromEntries(['forms.js','sculpt.js','moves.js'].map(file => ['/'+coast+file,execFileSync('git',['show','ai/wolfmux-map/next12:'+coast+file])])),
  '/current-whale.js': execFileSync('git',['show','ai/wolfmux-map/next12:'+coast+'whale.js']).toString()
    .replaceAll("from './", "from '/"+coast) + '\nexport {humpback};'
};
const browser = await chromium.launch({
  channel:'chrome',
  args:['--use-mock-keychain','--password-store=basic','--use-angle=metal','--enable-gpu']
});
try {
  const homepage = 'http://beasts.local/';
  const page = await browser.newPage({viewport:{width:1920,height:1680}});
  page.on('pageerror', error => console.error(error));
  await page.route('**/*', async route => {
    const url = route.request().url();
    if (!url.startsWith(homepage)) return route.abort();
    const path = new URL(url).pathname;
    if (path === '/') {
      return route.fulfill({contentType:'text/html',body:'<!doctype html><style>body{margin:0;background:#102239}</style>'});
    }
    if (modules[path]) return route.fulfill({contentType:'text/javascript',body:modules[path]});
    if (!path.startsWith('/'+full) && !path.startsWith('/config/wolfmux/map/web/vendor/')) return route.abort();
    return route.fulfill({contentType:'text/javascript',body:await readFile('.'+path)});
  });
  await page.goto(homepage);
  const results = await page.evaluate(async mode => {
    const web = '/config/wolfmux/map/web/';
    const T = await import(web+'vendor/three.module.min.js');
    const full = web+'themes/coast/full/';
    const {studio,palette} = await import(full+'finish.js');
    const {rig} = await import(full+'beast-rig.js');
    const {dragonShape,lionShape} = await import(full+'beast-shapes.js');
    const reference = await import('/reference.js');
    const renderer = new T.WebGLRenderer({antialias:true,preserveDrawingBuffer:true,alpha:true});
    renderer.shadowMap.enabled=true;
    renderer.shadowMap.type=T.PCFSoftShadowMap;
    const env=studio(renderer);
    const base=palette();
    const counts = {};
    const bounds = {};
    function measure(model) {
      let triangles = 0;
      model.traverse(node => {
        if (!node.isMesh) return;
        triangles += (node.geometry.index?.count ?? node.geometry.attributes.position.count)/3;
        node.castShadow = node.receiveShadow = true;
      });
      model.updateMatrixWorld(true);
      return [triangles,new T.Box3().setFromObject(model,true)];
    }
    function sceneFor() {
      const scene=new T.Scene();
      scene.environment=env.texture;
      scene.environmentIntensity=.64;
      const sun=new T.DirectionalLight(0xfff1d9,2.34);
      sun.position.set(-5,9,5);
      sun.castShadow=true;
      sun.shadow.mapSize.set(2048,2048);
      Object.assign(sun.shadow.camera,{top:8,bottom:-8,left:-8,right:8,near:.1,far:35});
      sun.shadow.normalBias=.034;
      sun.shadow.bias=-.00048;
      const edge=new T.DirectionalLight(0xb1e5ff,2.613);
      edge.position.set(5,6,-5);
      scene.add(sun,edge,new T.HemisphereLight(0xe0f4ff,0xdac3bf,1.228));
      const ground=new T.Mesh(new T.PlaneGeometry(80,80),new T.ShadowMaterial({opacity:.326}));
      ground.rotation.x=-Math.PI/2;
      ground.receiveShadow=true;
      scene.add(ground);
      return scene;
    }
    function shot(w,h,row,scene,model) {
      const camera=new T.OrthographicCamera(-row.view/2,row.view/2,row.view*h/(2*w),-row.view*h/(2*w),.01,140);
      const pitch=row.pitch??Math.atan2(7.6,31);
      const distance=Math.hypot(7.6,31);
      camera.position.set(0,row.center+distance*Math.sin(pitch),distance*Math.cos(pitch));
      camera.lookAt(0,row.center,0);
      const holder=new T.Group();
      holder.rotation.y=row.yaw;
      holder.position.x=row.x ?? 0;
      holder.scale.setScalar(row.scale??1);
      holder.add(model);
      scene.add(holder);
      const [triangles,box]=measure(holder);
      holder.position.y -= row.floor ?? box.min.y;
      renderer.render(scene,camera);
      scene.remove(holder);
      return [triangles,box];
    }
    function fillPanel(context,x,y,w,h) {
      context.save();
      context.translate(x,y);
      const gradient=context.createRadialGradient(w*.48,h*.51,0,w*.5,h*.5,w*.69);
      gradient.addColorStop(0,'#30465c');
      gradient.addColorStop(1,'#122236');
      context.fillStyle=gradient;
      context.fillRect(0,0,w,h);
      context.drawImage(renderer.domElement,0,0,w,h);
      context.restore();
    }

    const rootCanvas=document.createElement('canvas');
    const context=rootCanvas.getContext('2d');
    const dragons={name:'dragon',view:9.65,center:2.913,yaw:.106,shape:dragonShape};
    const lions={name:'lion',view:5.89,center:1.821,yaw:.891,x:.288,shape:lionShape};
    if (mode === 'compare') {
      const w=1024,h=802,top=120;
      rootCanvas.width=w*2;
      rootCanvas.height=top+h*2+60;
      renderer.setSize(w*2,h*2);
      context.fillStyle='#0c1826';
      context.fillRect(0,0,rootCanvas.width,rootCanvas.height);
      const rows=[dragons,lions];
      const keep=[];
      for (let row=0;row<rows.length;row++) {
        const item=rows[row];
        const scene=sceneFor();
        const assembled=rig(item.shape);
        keep.push(assembled);
        for (const [column,model] of [reference[item.name](base),assembled.object].entries()) {
          const [triangles,box]=shot(w,h,item,scene,model);
          const key=item.name+(column?' assembled':' study');
          counts[key]=triangles;
          bounds[key]=[box.min.toArray(),box.max.toArray()];
          fillPanel(context,column*w,top+row*h,w,h);
        }
      }
      keep.forEach(model=>model.dispose());
      context.fillStyle='#ffffff';
      context.font='600 50px system-ui';
      context.textAlign='center';
      context.fillText('Approved study',w/2,78);
      context.fillText('Built Full model',w*1.5,78);
      context.fillStyle='#34495e';
      context.fillRect(w-1,top,2,h*2);
      context.fillRect(0,top+h-1,w*2,2);
      context.fillStyle='#9ab2c8';
      context.font='26px system-ui';
      context.fillText('Dragon and lion · Same camera, light and scale within each row',w,rootCanvas.height-20);
    } else {
      const {build} = await import(full+'beasts.js');
      const whales={name:'whale',view:12,center:1.6,yaw:-.22};
      if (mode === 'whale') {
        const w=1024,h=720,top=108;
        rootCanvas.width=w*2;
        rootCanvas.height=h+top;
        renderer.setSize(w*2,h*2);
        context.fillStyle='#0c1826';
        context.fillRect(0,0,rootCanvas.width,rootCanvas.height);
        const {bake} = await import(web+'themes/coast/forms.js');
        const {humpback} = await import('/current-whale.js');
        const original=new T.Group();
        humpback(original);
        bake(original,new T.MeshLambertMaterial({vertexColors:true}));
        const assembled=build('whale');
        const scene=sceneFor();
        for (const [column,model] of [original,assembled.object].entries()) {
          const [tris,box]=shot(w,h,whales,scene,model);
          counts[column?'mechanical':'current']=tris;
          bounds[column?'mechanical':'current']=[box.min.toArray(),box.max.toArray()];
          fillPanel(context,column*w,top,w,h);
        }
        assembled.dispose();
        context.fillStyle='#ffffff';
        context.font='600 48px system-ui';
        context.textAlign='center';
        context.fillText('Current whale',w/2,72);
        context.fillText('Mechanical whale',w*1.5,72);
      } else {
        const columns=['quiet','working','waiting','asleep','light'];
        const probe=build('whale');
        const rows=probe?[dragons,lions,whales]:[dragons,lions];
        probe?.dispose();
        const w=430,h=350,top=58;
        rootCanvas.width=w*columns.length;
        const overviewTitle=44,overviewHeight=174;
        rootCanvas.height=h*rows.length+top+overviewTitle+overviewHeight;
        renderer.setSize(w*2,h*2);
        context.fillStyle='#0c1826';
        context.fillRect(0,0,rootCanvas.width,rootCanvas.height);
        context.fillStyle='#ffffff';
        context.font='600 24px system-ui';
        context.textAlign='center';
        columns.forEach((name,index)=>context.fillText(name,w*(index+.5),38));
        for (const [row,item] of rows.entries()) {
          const scene=sceneFor();
          let floor;
          for (const [column,state] of columns.entries()) {
            const figure=build(item.name,'pose-sheet',state==='light'?'light':'agent');
            if (state !== 'light') figure[state]();
            figure.update(.44);
            const [tris,box]=shot(w,h,{...item,floor},scene,figure.object);
            floor??=box.min.y;
            counts[item.name+' '+state]=tris;
            fillPanel(context,column*w,top+row*h,w,h);
            figure.dispose();
          }
        }

        // Archipelago's 900px-tall multi-team overview uses a 52.5-unit span
        // at a 37-degree elevation. Keep one output pixel per viewport pixel.
        const overviewY=top+h*rows.length;
        context.fillStyle='#ffffff';
        context.font='600 22px system-ui';
        context.fillText('Map overview scale · 900 px viewport',rootCanvas.width/2,overviewY+30);
        const layout=[
          {width:124,scale:.692,yaw:.212,center:2.3},
          {width:112,scale:1.022,yaw:1.008,center:1.8},
          {width:194,scale:1.085,yaw:-.22,center:1.55}
        ];
        for (const [column,state] of columns.entries()) {
          let x=column*w;
          for (const [index,item] of rows.entries()) {
            const tile=layout[index];
            const scene=sceneFor();
            const figure=build(item.name,'pose-sheet',state==='light'?'light':'agent');
            if (state !== 'light') figure[state]();
            figure.update(.44);
            renderer.setSize(tile.width*2,overviewHeight*2);
            shot(tile.width,overviewHeight,{
              ...tile,view:52.5*tile.width/900,pitch:37*Math.PI/180
            },scene,figure.object);
            fillPanel(context,x,overviewY+overviewTitle,tile.width,overviewHeight);
            x+=tile.width;
            figure.dispose();
          }
        }
      }
    }
    renderer.dispose();
    env.dispose();
    return {data:rootCanvas.toDataURL('image/png'),counts,bounds};
  },mode);
  if (mode === 'compare') {
    for (const name of ['dragon','lion']) {
      assert.equal(results.counts[name+' assembled'],results.counts[name+' study']);
      const original = results.bounds[name+' study'].flat();
      results.bounds[name+' assembled'].flat().forEach((value,index)=>assert.ok(Math.abs(value-original[index])<0.002, `${name} bound ${index}: ${value} versus ${original[index]}`));
    }
  }
  const name = mode === 'compare' ? 'mechanical-beasts-side-by-side' : 'mechanical-beasts-'+mode;
  await writeFile(resolve(output,name+'.png'),Buffer.from(results.data.split(',')[1],'base64'));
  await writeFile(resolve(output,name+'.json'),JSON.stringify({counts:results.counts,bounds:results.bounds},null,2)+'\n');
  console.log(name,results.counts);
} finally {
  await browser.close();
}
