import {V,PI,sin,cos,both,group,bone,block,ball,bar,rim,thread,shell,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function bolt(p,m,x,y,z){
  bar(p,m.dark,[x,y,z],[x,y,z+.041],.063,.061,6);
  block(p,m.silver,x,y,z+.043,.057,.009,.011).rotation.z=.61;
}

function chassis(body,m){
  block(body,m.dark,0,-.237,-.053,1.586,.743,1.233,.188);
  block(body,m.yellow,0,.184,0,1.894,1.041,1.362,.207);
  block(body,m.dark,0,.158,.654,1.171,.577,.153,.076);
  block(body,m.black,0,.147,.741,1.038,.473,.062,.022);
  for(let i=-3;i<=3;i++){
    block(body,i===0?m.amber:m.steel,i*.146,.141,.788,.082,.373,.059,.021);
  }
  for(const d of both){
    bolt(body,m,d*.694,.414,.669);bolt(body,m,d*.689,-.061,.677);
    const stack=group(body,d*.692,.517,-.547);
    bar(stack,m.shade,[0,0,0],[0,1.066,0],.138,.132);
    for(let i=0;i<4;i++)rim(stack,m.glove,.424+i*.076,.133,.133,.017,0,0,14);
    rim(stack,m.steel,1.066,.144,.144,.052,0,0,20);
    bar(stack,m.black,[0,1.064,0],[0,1.092,0],.104,.104);
    thread(body,m.carbon,[[d*.631,-.171,.529],[d*.812,-.362,.429],[d*.617,-.559,.224]],.061,9,9);
  }
  for(let i=0;i<4;i++)block(body,m.amber,-.294+.196*i,-.428,.571,.141,.046,.036);
}

function cab(head,m){
  block(head,m.shade,0,0,0,1.319,.884,.953,.176);
  block(head,m.black,0,.021,.442,1.197,.559,.184,.071);
  bar(head,m.dark,[0,.291,0],[0,.582,0],.719,.517,20);
  block(head,m.yellow,0,.374,.059,1.61,.209,1.23,.079);
  block(head,m.amber,0,.497,.049,.123,.114,1.073,.026);
  const beacon=bone(head,'beacon',-.396,.527,-.167);
  bar(beacon,m.dark,[0,0,0],[0,.094,0],.161,.161);
  ball(beacon,m.lamp,0,.122,0,.127,.126,.127);
  for(const d of both){
    const lens=bone(head,'lens'+d,d*.247,.062,.554);
    block(lens,m.glow,0,0,0,.321,.121,.044,.021);
    block(lens,m.eye,-.037,0,.026,.163,.074,.018,.008);
    bar(head,m.brass,[d*.609,0,0],[d*.734,0,0],.249,.209,12);
    bar(head,m.carbon,[d*.731,0,0],[d*.771,0,0],.139,.129,10);
    bolt(head,m,d*.46,-.296,.451);
  }
  for(let i=-2;i<=2;i++)block(head,m.steel,i*.091,-.183,.548,.056,.032,.028);
}

function legs(root,m,d){
  const upper=bone(root,'strut'+d,d*.538,-.316,-.071);
  bar(upper,m.dark,[0,.079,0],[0,-.703,0],.253,.249,16);
  bar(upper,m.silver,[0,-.406,0],[0,-.922,0],.161,.152,16);
  for(let i=0;i<3;i++)rim(upper,m.carbon,-.246-i*.084,.251,.251,.026,0,0,18);
  const foot=bone(root,'boot'+d,d*.644,-1.551,.132);
  block(foot,m.dark,0,.102,0,.944,.226,1.237,.085);
  block(foot,m.yellow,0,.357,0,.831,.457,1.093,.128);
  block(foot,m.shade,0,.559,-.144,.692,.344,.738,.068);
  for(let i=-1;i<=1;i++){
    block(foot,m.black,i*.194,.343,.534,.102,.237,.043,.012).rotation.z=-.415;
    block(foot,m.carbon,i*.326,.095,.553,.17,.191,.164,.027);
  }
  for(const side of both)bar(foot,m.steel,[side*.257,.421,-.167],[side*.257,.992,-.251],.047);
}

function limb(t,m,d){
  const arm=bone(t,'arm'+d,d*1.013,.37,0);
  const fore=bone(arm,'fore'+d,0,-.827,0),hand=bone(fore,'hand'+d,0,-.716,0);
  block(arm,m.yellow,0,-.121,0,.747,.728,1.121,.123);
  block(arm,m.dark,0,-.126,.537,.565,.286,.079,.031);
  for(let i=-1;i<=1;i++)block(arm,m.amber,i*.159,-.132,.581,.083,.248,.016).rotation.z=-.488;
  bar(arm,m.carbon,[0,-.312,0],[0,-.855,0],.207,.236);
  for(const s of both)bar(arm,m.silver,[s*.176,-.398,.159],[s*.176,-.771,.159],.046);
  bar(fore,m.dark,[-.323,0,0],[.323,0,0],.234,.234);
  bar(fore,m.yellow,[0,-.154,0],[0,-.593,0],.279,.357,16);
  rim(fore,m.shade,-.619,.329,.329,.071);
  if(d===-1){
    bar(hand,m.carbon,[0,.062,0],[0,-.109,0],.321,.263,14);
    for(const s of both){
      const claw=bone(hand,'claw'+s,s*.214,-.047,0);
      block(claw,m.steel,s*.048,-.167,0,.162,.347,.273,.038).rotation.z=s*.28;
      block(claw,m.shade,s*.042,-.416,0,.157,.278,.226,.032).rotation.z=-s*.476;
      ball(claw,m.amber,s*.091,-.304,.138,.068,.068,.023,9);
    }
  }else{
    for(const [metal,y,h,r,q] of [[m.amber,0,.125,.281,.264],[m.dark,.12,.174,.283,.186],
      [m.silver,.293,.191,.144,.119],[m.glow,.482,.081,.116,.086]]){
      bar(hand,metal,[0,-y,0],[0,-y-h,0],r,q,18);
    }
    const sparks=bone(hand,'sparks',0,-.572,0);
    for(let i=0;i<11;i++){
      const g=group(sparks);g.rotation.y=i*2.4;
      bar(g,i%2?m.light:m.eye,[.046,-.023,0],[.129+.109*(i%4),.051+.12*(i%3),0],.034,.004,5);
    }
  }
}

function create(base){
  const m={...base,yellow:dye(base.gold,0xff9d0c),amber:dye(base.gold,0xffc444),
    carbon:dye(base.shade,0x273851),lamp:dye(base.glow,0x60f7f7)};
  const root=group(),body=bone(root,'body',0,1.551,0),head=bone(body,'head',0,1.077,.034);
  chassis(body,m);cab(head,m);
  for(const d of both){legs(body,m,d);limb(body,m,d);}
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,action:a,follow:f,choice,tap,sway,direction:d}=m;
  const wait=state==='waiting',work=state==='working',sleep=state==='asleep';
  const press=work?Math.max(0,f):0;
  const spring=work?.103*(a-f):0;
  b.body.position.y+=.061*breath-.324*press+spring-(sleep?.581:0);
  b.body.position.x+=.117*sway+.185*a*d;
  b.body.rotation.y=work?.281*d*a:wait?.049*sway:.163*sway;
  b.body.rotation.x=work?.163+.19*press:wait?-.132:sleep?.218:-.068;
  b.head.rotation.y=(work?.352:wait?.73:.861)*a*d;
  b.head.rotation.x=work?.261+.214*a:sleep?.44:wait?-.277:choice===1?-.47*f:.085*sway;
  b.head.position.y+=.042*sin(t*1.756)-(sleep?.307:0);
  b.head.rotation.z=.134*f*d;
  for(const s of both){
    b['lens'+s].rotation.z=s*(wait?.288:work?.201:.046*sway);
    b['lens'+s].scale.y=sleep?.116:1;
    const boot=b['boot'+s],strut=b['strut'+s];
    boot.quaternion.copy(b.body.quaternion).invert();
    boot.position.set(s*.644,0,.132).sub(b.body.position).applyQuaternion(boot.quaternion);
    strut.scale.y=1-.29*press-(sleep?.492:0);
    b['claw'+s].rotation.z=s*(work?-.379*a:wait?.413+.241*tap:.142);
  }
  b.sparks.scale.setScalar(.0001);
  if(work){
    grasp(b.arm1,b.fore1,b.hand1,V(.517+.254*d*a,-.036+.077*breath,1.145),
      V(1,-.341,.316),-.593-.242*a,0,.186*d*a);
    grasp(b['arm-1'],b['fore-1'],b['hand-1'],V(-.409+.195*d*a,-.257+.128*f,1.039),
      V(-1,-.261,.143),-.416-.311*a,0,.328*f);
    b.sparks.scale.setScalar(.001+press**4*(.812+.318*sin(28*t)));
    b.sparks.rotation.y=t*9;
  }else{
    b.arm1.rotation.z=sleep?.923:.501;
    b.fore1.rotation.x=sleep?-1.139:-.578;
    b.hand1.rotation.x=sleep?-.517:.372;
    if(wait){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.083);
      b.arm1.rotation.z+=.122*tap;
    } else {
      b['arm-1'].rotation.z=sleep?-.794:-.506-(choice===1?.881*f:0);
      b['fore-1'].rotation.x=sleep?-1.459:-.597-(choice===2?.696*a:0);
    }
  }
}
export const builder={height:4.061,create,pose};
