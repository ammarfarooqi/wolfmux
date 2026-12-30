import {V,PI,sin,cos,both,group,bone,ball,block,bar,thread,tuft,rim,blend,star,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function plume(parent,m,length){
  const g=group(parent);
  tuft(g,m.gold,[[0,-.034,0,.035],[.035,.514*length,.04,.024],[.21*length,length,0,.002]]);
  for(const s of both)for(let i=0;i<8;i++){
    const v=i/8,r=(.062+.14*sin(PI*(.17+.771*v)))*length;
    const x=.206*v*v*length,y=(.118+.723*v)*length;
    tuft(g,i<2?m.peach:m.linen,[[x,y,0,.041*length],[x+s*r*.627,y+.088*length,0,.064*length],
      [x+s*r+.054*length,y+.226*length,-.045,.001]],7,6);
  }
  return g;
}

function create(base){
  const m={...base,berry:dye(base.red,0xc62856),peach:dye(base.red,0xff7253),ink:dye(base.blue,0x38214a)};
  const root=group(),body=bone(root,'body',0,1.219,0);
  for(const s of both){
    const foot=bone(root,'foot'+s,s*.261,.068,s*.072);
    for(let j=-1;j<=1;j++)tuft(foot,m.brass,[[0,.035,-.076,.071],[.131*j,.035,.176,.059],[.189*j,.003,.367-.081*Math.abs(j),.007]],8,8);
    const leg=bone(foot,'leg'+s,0,.033,-.038);
    bar(leg,m.ink,[0,0,0],[s*.068,.48,-.067],.049,.074);
    ball(leg,m.gold,s*.068,.48,-.067,.095);
    bar(leg,m.ink,[s*.068,.48,-.067],[0,1.062,0],.074,.141);
    rim(leg,m.gold,.123,.062,.064,.018,-.018,0,12);
    for(let i=0;i<3;i++){
      const z=-.451-.121*i;
      tuft(body,i===0?m.ink:m.berry,[[0,0,z+.284,.238],[s*.197,.039,z-.113,.174],[s*.313,.224,z-.519,.018]],9,9);
    }
    const arm=bone(body,'arm'+s,s*.496,.208,0),fore=bone(arm,'fore'+s,0,-.637,0);
    const hand=bone(fore,'hand'+s,0,-.656,0);
    ball(arm,m.berry,0,-.261,0,.286,.463,.293,18);
    for(let i=-2;i<=2;i++){
      const feather=group(fore,.084*i,.173,-.02*Math.abs(i));
      feather.rotation.z=i*.161;
      const h=.964-.055*Math.abs(i);
      tuft(feather,m.ink,[[0,0,0,.095],[0,-.429,0,.139],[0,-h,0,.017]],9,9);
      ball(feather,m.berry,0,-.25,.043,.126,.366,.133,12);
      ball(feather,m.peach,0,-.527,.115,.067,.119,.047,10);
    }
    for(let i=-1;i<=1;i++){
      ball(arm,m.peach,.133*i,-.322,.241,.096,.21,.061,12).rotation.z=i*.186;
      tuft(hand,m.ink,[[.063*i,0,.018,.067],[.093*i,-.191,.033,.078],[.064*i,-.338,.136,.009]],8,8);
    }
    rim(fore,m.gold,-.485,.291,.169,.026,0,0,20);
  }
  ball(body,m.ink,0,.027,0,.584,.579,.673,24);
  ball(body,m.linen,0,.084,.233,.459,.512,.531,20);
  for(const s of both){
    tuft(body,m.berry,[[s*.548,.156,.024,.117],[s*.349,.283,.564,.114],[0,.04,.742,.047]]);
    for(let i=0;i<3;i++)ball(body,m.gold,s*.105,-.048-i*.139,.749-.071*i,.038,.041,.027,10);
  }
  const neck=bone(body,'neck',-.141,.362,.084),head=bone(neck,'head',-.114,1.009,.036);
  blend(tuft(body,m.linen,[[0,.171,.117,.364],[-.252,.526,.129,.248],[-.182,.88,-.037,.185],
    [-.294,1.223,.025,.22],[-.234,1.41,.139,.249]],24,18),neck,(_,v)=>Math.min(1,v*1.61));
  rim(neck,m.berry,.156,.294,.268,.099,.017);
  star(neck,m.gold,-.042,.098,.394,.147);
  ball(neck,m.gem,-.042,.091,.412,.043);
  ball(head,m.linen,0,.056,0,.612,.554,.541,28);
  for(const s of both){
    const eye=bone(head,'eye'+s,s*.254,.058,.448);
    ball(eye,m.berry,0,0,0,.179,.216,.084);
    ball(eye,m.black,-s*.012,0,.059,.134,.174,.076);
    ball(eye,m.eye,-.046,.066,.132,.039,.05,.016,10);
    const brow=bone(head,'brow'+s,s*.232,.249,.433);
    tuft(brow,m.ink,[[-s*.178,0,.061,.028],[0,.046,.02,.046],[s*.206,.007,-.113,.003]]);
    for(let j=0;j<3;j++)ball(head,m.peach,s*(.386+.047*j),-.153+.029*j,.351-.046*j,.026,.039,.031,8);
  }
  tuft(head,m.brass,[[0,-.101,.391,.186],[0,-.166,.728,.109],[0,-.31,1.03,.067],[0,-.481,1.143,.005]],18,14);
  tuft(head,m.gold,[[0,-.117,.457,.136],[0,-.094,.707,.113],[0,-.224,.997,.072],[0,-.431,1.13,.006]],18,14);
  const hat=bone(head,'hat',0,.417,-.032);
  ball(hat,m.berry,0,.119,0,.693,.332,.643,24);
  ball(hat,m.ink,0,-.008,0,.635,.128,.594,24);
  rim(hat,m.gold,-.054,.602,.562,.024);
  const pin=group(hat,-.475,.014,.371);pin.rotation.z=.957;
  plume(pin,m,.866);
  ball(pin,m.gold,0,0,.084,.106);
  ball(pin,m.gem,0,0,.169,.051);
  const pen=bone(body,'pen',0,0,0);
  bar(pen,m.gold,[0,0,0],[0,.912,0],.021,.056,12);
  bar(pen,m.ink,[0,0,0],[0,.138,0],.003,.044,10);
  for(const y of [.301,.418,.762,.814])rim(pen,m.brass,y,.062,.062,.019,0,0,12);
  plume(group(pen,0,.813,0),m,1.064);
  const paper=bone(body,'paper',0,.024,1.103);
  block(paper,m.linen,0,0,0,1.288,.819,.043,.011);
  for(const s of both){
    bar(paper,m.linen,[s*.608,-.427,0],[s*.608,.427,0],.087,.087,16);
    for(const k of both)ball(paper,m.gold,s*.608,k*.426,0,.082,.068,.082,12);
  }
  for(let i=0;i<5;i++){
    const y=.256-.119*i;
    thread(paper,m.ink,[[-.473,y,.031],[-.194,y+.021,.031],[.088,y,.031],[.438-.113*(i%3),y+.01,.031]],.012,8,5);
  }
  ball(paper,m.berry,.369,-.269,.047,.105,.104,.033);
  star(paper,m.gold,.369,-.269,.078,.068);
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y+=.043*breath-(sleep?.547:work?.111:0);
  b.body.rotation.set(sleep?.244:work?.136:wait?-.087:0,.129*sway,wait?-.163:.046*sway);
  b.neck.rotation.set(sleep?.876:work?.355+.115*f:wait?-.181:-.093+.071*breath,0,sleep?-.428:wait?-.372:work?-.207:.098*sway);
  b.head.rotation.set(sleep?.013:work?.022+.073*a:wait?-.121:.051,work?.34+.362*a:wait?.417*d*f:sleep?.613:.786*d*a,
    sleep?.316:work?.135:wait?.347:.165*sway);
  b.hat.rotation.z=.235+.078*breath;
  for(const s of both){
    b['leg'+s].scale.y=sleep?.436:work?.909:1;
    b['eye'+s].scale.y=sleep?.042:1-.926*Math.max(0,cos(1.418*t+1.202))**91;
    b['brow'+s].rotation.z=s*(work?.215:wait?.331:.125*sway);
    if(wait&&s===1)b.foot1.rotation.x=-.566*tap;
  }
  if(work){
    b.paper.rotation.x=-1.178;
    b.pen.position.set(-.313+.652*a,.089+.039*f,1.107+.087*sin(12*a));
    b.pen.rotation.set(.149,-.263,-.549-.218*f);
    grasp(b.arm1,b.fore1,b.hand1,b.pen.position.clone().add(V(.26,.354,.124)),V(1,.042,.076),0,0,-.399);
    grasp(b['arm-1'],b['fore-1'],b['hand-1'],V(-.581,.059,1.059),V(-1,-.309,.097),0,0,.174);
  }else{
    b.paper.scale.setScalar(.0001);
    if(wait||sleep)b.pen.scale.setScalar(.0001);
    if(wait){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.598);
      b['fore-1'].scale.y=1.321;
      b['arm-1'].rotation.z+=.179;
    }
    for(const s of both){
      if(wait&&s<0)continue;
      if(sleep)grasp(b['arm'+s],b['fore'+s],b['hand'+s],V(.17*s,.065,.683),V(s,.116,0),0,0,-s*1.326);
      else b['arm'+s].rotation.z=s*((wait?1.052:.851)+.066*breath);
    }
    if(!sleep&&!wait){
      grasp(b.arm1,b.fore1,b.hand1,V(.824,-.411,.598),V(1,-.33,.158),0,0,-.083);
      b.pen.position.set(.652,-.978,.704);
      b.pen.rotation.z=-.378-.077*breath;
    }
  }
}
export const writer={height:3.811,create,pose};
