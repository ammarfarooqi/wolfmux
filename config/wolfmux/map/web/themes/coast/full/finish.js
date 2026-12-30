import {T,V,PI,tau,sin,cos} from './forge.js';

export function random(seed){
  return ()=>((seed=Math.imul(seed,1664525)+1013904223>>>0)/4294967296);
}
function finish(kind,size){
  const dice=random(392),N=size*size,heights=new Float32Array(N),tone=new Uint8Array(4*N),norm=new Uint8Array(4*N);
  const metal=kind==='metal',cloth=kind==='cloth',wood=kind==='wood';
  const samples=Array.from({length:256*256},()=>dice()-.5);
  const at=(x,y)=>samples[(x&255)+((y&255)<<8)];
  function noise(x,y){
    const a=Math.floor(x),b=Math.floor(y),u=x-a,v=y-b;
    return (1-v)*((1-u)*at(a,b)+u*at(a+1,b))+v*((1-u)*at(a,b+1)+u*at(a+1,b+1));
  }
  for(let y=0;y<size;y++)for(let x=0;x<size;x++){
    const u=x/size,v=y/size,i=x+y*size;
    const grain=dice()-.5,patch=noise(8*u,8*v)+.63*noise(32*u,32*v)+.33*noise(128*u,128*v);
    let h=patch+.425*grain;
    if(metal)h=.033*patch+.038*grain+.201*noise(3*u,y);
    if(cloth)h=.076*patch+.122*grain+.13*cos(x*PI/2)*sin(y*PI/2)+.119*sin((x+y)*PI/2);
    if(wood)h=.546*noise(70*u+1.24*patch,3*v)+.262*noise(200*u,v*2)+.38*patch;
    heights[i]=h;
    const light=Math.min(255,Math.max(90,Math.floor((metal?235:218)+(metal?86:80)*h)));
    tone.set([light,light,light,255],4*i);
  }
  if(metal)for(let line=0;line<95;line++){
    const x=dice()*size,y=dice()*size,a=dice()*tau,len=3+42*dice()**3;
    for(let k=0;k<len;k++){
      const i=(Math.floor(x+cos(a)*k)&(size-1))+size*(Math.floor(y+sin(a)*k)&(size-1));
      heights[i]-=.543;
      tone.set([157,159,165,255],i*4);
    }
  }
  for(let i=0;i<N;i++){
    const n=V(heights[i]-heights[(i+1)%N],heights[i]-heights[(i+size)%N],1).normalize();
    norm.set([128+127*n.x,128+127*n.y,128+127*n.z,255],4*i);
  }
  return [tone,norm].map((data,i)=>{
    const map=new T.DataTexture(data,size,size);
    map.wrapS=map.wrapT=T.RepeatWrapping;
    map.magFilter=T.LinearFilter;map.minFilter=T.LinearMipmapLinearFilter;
    map.generateMipmaps=true;map.anisotropy=4;
    if(!i)map.colorSpace=T.SRGBColorSpace;
    map.needsUpdate=true;
    return map;
  });
}
export function palette(){
  const maps=new Map();
  function surface(color,metalness,roughness,kind,depth=.33,side=T.DoubleSide){
    if(!maps.has(kind))maps.set(kind,finish(kind,kind==='metal'||kind==='stone'?512:256));
    const [map,normalMap]=maps.get(kind);
    return new T.MeshStandardMaterial({color,metalness,roughness,map,normalMap,normalScale:new T.Vector2(depth,depth),side});
  }
  const metal=(c,r=.34)=>surface(c,.848,r*.739,'metal',.514),cloth=c=>surface(c,0,.86,'cloth',.834);
  return {
    steel:metal(0xadcade),silver:metal(0xe0e8ee,.258),shade:metal(0x455775,.427),dark:metal(0x26314a,.51),
    gold:metal(0xffc15b,.323),brass:metal(0xc18032,.375),teal:metal(0x08708a,.281),
    black:surface(0x11121c,0,.86,'hide'),leather:surface(0x793c23,.05,.611,'hide',.726),
    glove:surface(0x402730,.035,.724,'hide',.61),thread:cloth(0xffcb75),
    red:cloth(0xd62743),scarlet:cloth(0xff4641),wine:cloth(0x71162e),blue:cloth(0x063f5e),
    linen:cloth(0xefe1c0),wood:surface(0x914e2c,.018,.814,'wood',.71),
    gem:new T.MeshStandardMaterial({color:0x056f89,emissive:new T.Color(.006,2.322,4.891),metalness:.353,roughness:.146}),
    eye:new T.MeshBasicMaterial({color:0xbfffff}),glow:new T.MeshStandardMaterial({color:0x03c0dc,emissive:0x008498,metalness:.31,roughness:.137}),
    light:new T.MeshBasicMaterial({color:0xffdf82}),
    stones:[0xa99a87,0x988d84,0xb9a68b,0xa79680,0xc5b89f].map(c=>surface(c,.008,.908,'stone',.734))
  };
}

function textureSampler(shader,layers,field,name,neutral){
  const uniforms=[],samples=[];
  for(const [index,layer] of layers.entries()){
    const texture=layer[field];
    if(!texture)continue;
    const uniform=name+index;
    shader.uniforms[uniform]={value:texture};
    uniforms.push(`uniform sampler2D ${uniform};`);
    samples.push(`if(vSurface.x > ${index+.5} && vSurface.x < ${index+1.5})
      return textureGrad(${uniform},uv,dx,dy);`);
  }
  // Compute derivatives before choosing a texture, so each material keeps
  // its original filtering at triangle boundaries and at a distance.
  return `${uniforms.join('\n')}
    vec4 ${name}(vec2 uv){
      vec2 dx=dFdx(uv),dy=dFdy(uv);
      ${samples.join('\n')}
      return ${neutral};
    }`;
}

class CompactFinish extends T.MeshStandardMaterial {
  constructor(layers=[]){
    super({
      vertexColors:true,side:T.DoubleSide,
      map:layers.find(layer=>layer.map)?.map??null,
      normalMap:layers.find(layer=>layer.normalMap)?.normalMap??null,
    });
    this.layers=layers;
  }
  copy(source){
    super.copy(source);
    this.layers=source.layers;
    return this;
  }
  customProgramCacheKey(){
    return 'compact-finish:'+this.layers.map(({map,normalMap})=>`${+!!map}${+!!normalMap}`).join('-');
  }
  onBeforeCompile(shader){
    const varyings='varying vec3 vFinish;\nvarying vec3 vEmission;\nvarying vec3 vSurface;';
    const tone=textureSampler(shader,this.layers,'map','compactTone','vec4(1.0)');
    const normals=textureSampler(shader,this.layers,'normalMap','compactNormal','vec4(0.5,0.5,1.0,1.0)');
    shader.vertexShader=shader.vertexShader
      .replace('#include <common>', `#include <common>
        attribute vec3 compactFinish;
        attribute vec3 compactEmission;
        attribute vec3 compactSurface;
        ${varyings}`)
      .replace('#include <begin_vertex>', `#include <begin_vertex>
        vFinish = compactFinish;
        vEmission = compactEmission;
        vSurface = compactSurface;`);
    shader.fragmentShader=shader.fragmentShader
      .replace('#include <common>', `#include <common>\n${varyings}\n${tone}\n${normals}`)
      .replace('#include <color_fragment>', `#include <color_fragment>
        diffuseColor.rgb *= 1.0 - vFinish.z;`)
      .replace('#include <map_fragment>',T.ShaderChunk.map_fragment
        .replace('texture2D( map, vMapUv )','compactTone( vMapUv )'))
      .replace('#include <normal_fragment_maps>',T.ShaderChunk.normal_fragment_maps
        .replaceAll('texture2D( normalMap, vNormalMapUv )','compactNormal( vNormalMapUv )')
        .replace('mapN.xy *= normalScale','mapN.xy *= vSurface.yz'))
      .replace('#include <roughnessmap_fragment>', `#include <roughnessmap_fragment>
        roughnessFactor = vFinish.x;`)
      .replace('#include <metalnessmap_fragment>', `#include <metalnessmap_fragment>
        metalnessFactor = vFinish.y;`)
      .replace('#include <emissivemap_fragment>', `#include <emissivemap_fragment>
        totalEmissiveRadiance += vEmission;`);
  }
}

// Distant meshes select the source textures and finishes per vertex.
// Combining the groups makes one draw, including on a fading silhouette.
export function compactFinish(mesh){
  const {geometry,material}=mesh;
  const components=geometry.attributes.position.count*3;
  const dyes=new Float32Array(components);
  const finish=new Float32Array(components);
  const emission=new Float32Array(components);
  const surface=new Float32Array(components);
  const layers=[];
  const index=geometry.index.array;
  for(const {start,count,materialIndex} of geometry.groups){
    const source=material[materialIndex];
    const unlit=source.isMeshBasicMaterial;
    const glow=unlit?source.color:source.emissive;
    const intensity=unlit?1:(source.emissiveIntensity??0);
    const {map,normalMap,normalScale}=source;
    let layer=-1;
    if(map||normalMap){
      layer=layers.findIndex(pair=>pair.map===map&&pair.normalMap===normalMap);
      if(layer<0){
        layer=layers.length;
        layers.push({map,normalMap});
      }
    }
    for(let i=start;i<start+count;i++){
      const offset=index[i]*3;
      source.color.toArray(dyes,offset);
      finish[offset]=source.roughness??1;
      finish[offset+1]=source.metalness??0;
      finish[offset+2]=unlit?1:0;
      surface[offset]=layer+1;
      surface[offset+1]=normalScale?.x??0;
      surface[offset+2]=normalScale?.y??0;
      if(glow){
        emission[offset]=glow.r*intensity;
        emission[offset+1]=glow.g*intensity;
        emission[offset+2]=glow.b*intensity;
      }
    }
  }
  geometry.setAttribute('color',new T.BufferAttribute(dyes,3));
  geometry.setAttribute('compactFinish',new T.BufferAttribute(finish,3));
  geometry.setAttribute('compactEmission',new T.BufferAttribute(emission,3));
  geometry.setAttribute('compactSurface',new T.BufferAttribute(surface,3));
  geometry.clearGroups();
  geometry.addGroup(0,index.length,0);
  mesh.material=[new CompactFinish(layers)];
}

// Procedural sky and two broad softboxes for readable curved metal.
export function studio(renderer){
  const w=512,h=256,pixels=new Float32Array(w*h*4);
  const a=V(-.92,.64,.33).normalize(),b=V(.68,.364,-.749).normalize(),c=V(.273,.134,.925).normalize();
  for(let y=0;y<h;y++)for(let x=0;x<w;x++){
    const lon=tau*x/w-PI,lat=PI*y/h-PI/2;
    const d=V(cos(lon)*cos(lat),sin(lat),sin(lon)*cos(lat));
    const A=18.49*Math.max(0,d.dot(a))**56,B=16.61*Math.max(0,d.dot(b))**72,C=2.436*Math.max(0,d.dot(c))**128;
    const sky=.087+.366*Math.max(0,d.y),floor=.09*Math.max(0,-d.y);
    const panel=(Math.abs(d.y-.151)<.092&&d.z>.25?1.99:0)+(d.x<-.621&&Math.abs(d.z+.152)<.134?2.954:0);
    pixels.set([.74*sky+A+.187*B+C+floor+panel,.931*sky+.628*A+.723*B+C+.56*floor+panel,
      1.364*sky+.31*A+1.327*B+.961*C+panel,1],4*(x+w*y));
  }
  const map=new T.DataTexture(pixels,w,h,T.RGBAFormat,T.FloatType);
  map.mapping=T.EquirectangularReflectionMapping;
  map.needsUpdate=true;
  const pmrem=new T.PMREMGenerator(renderer),target=pmrem.fromEquirectangular(map);
  pmrem.dispose();map.dispose();
  return target;
}
