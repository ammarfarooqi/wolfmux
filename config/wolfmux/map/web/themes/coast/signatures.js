import { ball, bake, group, rock, stick, TAU } from './forms.js';
import { gold, ice, milk, plate, sides, sweep } from './sculpt.js';
import { clamp, skipped, smooth } from './moves.js';

const {cos,sin,PI}=Math;
const pulse=(p,a,b)=>sin(PI*clamp((p-a)/(b-a)));
const lift=p=>smooth(p/.26)*smooth((1-p)/.28);
const red=0xff533d,blue=0x4198ff,pink=0xff58a7;

// Place a stroke in world space from a moving joint. It can follow a hand
// without inheriting its twist or being destroyed in a workstation rebuild.
function pin(fx,joint,x,y,z){
  joint.localToWorld(fx.position.set(x,y,z));
  fx.parent.worldToLocal(fx.position);
}
function arc(g,c,x,y,r,a,b,w=.075,z=0){
  const points=[];
  for(let i=0;i<=12;i++){
    const u=i/12,t=a+(b-a)*u;
    points.push([x+r*cos(t),y+r*sin(t),z,w*(.07+.93*sin(PI*u))]);
  }
  sweep(g,c,points,21,6);
}
function star(g,c,x,y,r){
  for(let k=0;k<4;k++){
    const a=k*PI/2;
    stick(g,c,[x,y,0],[x+r*cos(a),y+r*sin(a),0],r*.207,.006);
  }
}
function sparks(g){
  for(let i=0;i<11;i++){
    const a=i*2.4,r=.614+.142*(i%4);
    rock(g,i%2?milk:gold,r*cos(a),r*sin(a),0,.074,.248,.073).rotation.z=a-PI/2;
  }
}

const moves={
  captainHowl:['lead',1.9,g=>{
    for(let i=0;i<3;i++)arc(g,i===1?ice:milk,0,0,.667+i*.448,.276,2.865,.087);
  },(r,j,f,p,k)=>{
    const howl=pulse(p,.14,.97);
    j.head.rotation.x-=1.014*k;
    j.body.rotation.x-=.266*k;
    j.tail.rotation.z-=1.027*howl;
    for(const s of sides)j['arm'+s].rotation.z+=s*.748*k;
    pin(f,j.head,0,.1,.994);
    f.scale.setScalar(1.32*howl);
    f.rotation.z=-.283+.169*sin(p*TAU);
  }],
  mechSalute:['builder',1.6,sparks,(r,j,f,p,k)=>{
    const cross=pulse(p,0,.45),punch=smooth((p-.28)/.163)*k;
    j.body.position.y+=.225*punch-.226*cross;
    for(const s of sides)j['arm'+s].rotation.z-=s*1.324*cross;
    j.arm1.rotation.z+=2.357*punch;
    j.wrist1.rotation.x+=1.38*punch;
    j['arm-1'].rotation.x-=1.021*punch;
    j.head.rotation.z+=.364*punch;
    pin(f,j.wrist1,0,-.907,0);
    f.rotation.z=2*p;
    f.scale.setScalar(pulse(p,.377,.951));
  }],
  inkBloom:['designer',1.8,g=>{
    for(let i=0;i<4;i++){
      const a=i*PI/2,c=[ice,gold,red,blue][i];
      arc(g,c,0,0,1.733,a,a+1.371,.154);
      ball(g,c,1.977*cos(a),1.977*sin(a),0,.163);
    }
  },(r,j,f,p,k)=>{
    const turn=TAU*smooth(p);
    j.body.position.y+=.726*k;
    j.body.rotation.z+=.313*sin(turn);
    for(const s of sides)for(let i=0;i<2;i++){
      const key=s+','+i;
      j['arm'+key].rotation.z+=s*(i?.429:-.508)*k+.547*sin(turn);
      j['brush'+key].rotation.z+=turn;
    }
    pin(f,j.body,0,.262,0);
    f.rotation.z=turn;
  }],
  owlFocus:['reviewer',1.5,g=>{
    star(g,milk,0,0,.946);
    for(const s of sides)star(g,gold,s*.59,.37,.227);
  },(r,j,f,p,k)=>{
    j.head.rotation.x-=.673*k;
    j.head.rotation.y+=.435*k;
    j.arm1.rotation.z+=1.697*k;
    j.tool.rotation.z+=.397*k;
    j.tool.position.y+=.932*k;
    j.tool.position.x-=.371*k;
    pin(f,j.tool,0,.898,.146);
    f.rotation.z=.776*p;
    f.scale.setScalar(1.112*pulse(p,.274,.903));
  }],
  stampDive:['checker',1.6,g=>{
    for(let i=0;i<8;i++)arc(g,i%2?ice:milk,0,0,1.459,i*PI/4,(i+.867)*PI/4,.127);
  },(r,j,f,p,k)=>{
    const rise=pulse(p,0,.442)+.626*pulse(p,.442,.754);
    const hit=pulse(p,.377,.569)+pulse(p,.708,.931);
    j.body.position.y+=1.944*rise-.256*hit;
    j.body.rotation.z+=.346*rise;
    j.tool.position.y-=.445*hit;
    for(const s of sides)j['rotor'+s].rotation.y+=s*TAU*6*p;
    pin(f,r,0,.179,0);
    f.rotation.x=-PI/2;
    f.scale.setScalar(1.232*hit);
  }],
  shieldWall:['security',1.8,g=>{
    for(let i=-2;i<=2;i++){
      const tile=group(g,i*.869,.164*i*i,-.191*i*i,i*.316);
      plate(tile,i%2?blue:ice,0,[[-.39,.499],[0,.637],[.39,.499],[.351,-.171],[0,-.59],[-.351,-.171]],.077);
      star(group(tile,0,.112,.115),milk,0,0,.281);
    }
  },(r,j,f,p,k)=>{
    j.tool.position.y+=.876*pulse(p,0,.336)-.357*k;
    j.shield.position.y+=.593*k;
    j.shield.position.z+=.47*k;
    j.body.position.y-=.231*k;
    j.tail.rotation.x+=.636*k;
    pin(f,r,0,1.212,1.416);
    f.rotation.y=r.rotation.y;
    f.scale.setScalar(smooth((p-.217)/.215)*k);
  }],
  lanternArc:['reader',2.1,g=>{
    star(g,milk,0,0,.644);
    for(let i=0;i<3;i++)arc(g,gold,0,0,.762,i*TAU/3,i*TAU/3+1.796,.071);
  },(r,j,f,p,k)=>{
    const spin=TAU*smooth(p);
    j.body.rotation.z+=.388*k;
    j.head.rotation.x-=.473*k;
    j.shell.rotation.z-=.529*k;
    j.lamp.rotation.z-=spin;
    j.lamp.scale.x+=1.471*k;
    j.lamp.position.y+=.281*k;
    pin(f,j.lamp,-.602,.096,.091);
    f.rotation.z=-spin;
  }],
  quillFlourish:['writer',1.8,g=>{
    const line=[];
    for(let i=0;i<=32;i++){
      const a=TAU*i/32;
      line.push([1.72*sin(a),.687*sin(2*a),-.072*cos(a),.021+.058*(1-cos(a))]);
    }
    sweep(g,0x69f6ff,line,46,7);
    star(g,milk,1.57,.562,.412);
  },(r,j,f,p,k)=>{
    const a=TAU*smooth(p);
    j.body.scale.y+=.229*k;
    j.head.rotation.y+=.529*sin(a);
    j.arm1.position.x+=.875*sin(a);
    j.arm1.position.y+=.517*k+.587*sin(2*a);
    j.tool.rotation.z+=.745*cos(a)*k;
    pin(f,r,0,1.813,1.098);
    f.rotation.z=.253;
  }],
  wingDash:['comms',1.5,g=>{
    for(let i=0;i<3;i++)arc(g,[gold,milk,pink][i],0,0,1.629-i*.231,0,2.994-i*.448,.087);
  },(r,j,f,p,k)=>{
    const a=TAU*smooth(p);
    pin(f,r,0,2.764,0);
    r.position.x+=1.629*sin(a);
    r.position.y+=1.496*(1-cos(a));
    j.body.rotation.z+=.973*sin(a);
    for(const s of sides)j['wing'+s].rotation.x+=k*.931*sin(6*a);
    f.rotation.z=a-1.5*PI;
  }],
  wrenchSpin:['operator',1.7,g=>{
    for(const s of sides)arc(g,s<0?ice:milk,0,0,1.155,s*PI/2,s*PI/2+2.281,.071);
  },(r,j,f,p,k)=>{
    const toss=clamp((p-.146)/.688),h=4*toss*(1-toss);
    const angle=TAU*2*toss;
    j.body.position.y-=.236*(pulse(p,0,.217)+pulse(p,.779,1));
    j.head.rotation.x-=.793*h;
    j['arm-1'].rotation.z-=.485*k;
    // Spin around the wrench's centre of mass, then return the grip to the hand.
    j.tool.rotation.z+=angle;
    j.tool.position.x+=.422*sin(angle);
    j.tool.position.y+=2.111*h+.422*(1-cos(angle));
    pin(f,j.tool,0,.422,0);
    f.rotation.z=angle;
    f.scale.setScalar(h);
  }],
  wheelHop:['crew',1.5,g=>{
    for(const s of sides)for(let i=0;i<3;i++){
      const x=s*(.518+i*.384);
      ball(g,i%2?gold:milk,x,.426-i*.13,0,.133,.275,.117).rotation.z=-s*.895;
    }
  },(r,j,f,p,k)=>{
    const h=pulse(p,0,.565)+.614*pulse(p,.565,1);
    pin(f,r,0,.12,0);
    r.position.y+=1.826*h;
    r.rotation.y+=TAU*smooth(p);
    j.body.rotation.z+=.592*h;
    j.wheel.rotation.z-=TAU*2*p;
    for(const s of sides)j['arm'+s].rotation.z+=s*1.562*h;
    f.scale.setScalar(1.142*h);
  }]
};

// Only build each stroke on first use. Resolve the performer again each tick
// because the latest agent state may have replaced its model at the table.
export function signatures(parent,material,clock,still,animations,states){
  const commands={};
  for(const [name,[job,duration,make,draw]] of Object.entries(moves)){
    let fx;
    commands[name]=id=>{
      if(still()||clock.busy||!animations.has(id)||(states.get(id)?.job??animations.get(id).job)!==job)return skipped();
      if(!fx){
        fx=group(parent);
        make(fx);
        bake(fx,material).castShadow=false;
      }
      let performer,progress;
      function pose(root,j){
        const k=lift(progress);
        fx.scale.setScalar(k);
        draw(root,j,fx,progress,k);
        fx.visible=fx.scale.x>.015;
      }
      return clock.start(duration,p=>{
        progress=p;
        fx.visible=false;
        performer=animations.get(id);
        if(performer?.job===job)performer.solo=pose;
      },()=>{
        fx.visible=false;
        if(performer?.solo===pose)performer.resetSolo();
      });
    };
  }
  return commands;
}
