import {V,sin,cos,both,group,bone,ball,block,bar,thread,tuft,plate,rim,star,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function create(base){
  const m={...base,azure:dye(base.blue,0x1e61cc),mint:dye(base.glove,0x29d4cb),pink:dye(base.red,0xff7494)};
  const root=group(),body=bone(root,'body',0,1.356,0),head=bone(body,'head',0,.837,.081);
  ball(body,m.azure,0,0,0,.528,.722,.479,22);
  ball(body,m.blue,0,-.041,.171,.432,.576,.391,20);
  rim(body,m.leather,-.321,.502,.451,.065);
  thread(body,m.leather,[[-.294,.582,.13],[-.164,.375,.465],[.201,-.048,.536],[.419,-.288,.258]],.081);
  block(body,m.leather,.403,-.28,.357,.592,.437,.226,.074);
  block(body,m.wood,.403,-.214,.459,.607,.235,.094,.034);
  block(body,m.gold,.403,-.313,.524,.098,.116,.038,.012);
  for(const s of both){
    const wing=bone(body,'wing'+s,s*.347,.198,-.287);
    const panel=group(wing);
    const sail=(mat,z,pts)=>plate(panel,mat,z,pts.map(([x,y])=>[s*x,y]),.057,.024);
    sail(m.azure,0,[[0,.06],[.591,.979],[1.344,1.198],[1.193,.405],[.653,.021],[1.052,-.482],[.614,-.628],[0,-.312]]);
    sail(m.mint,.096,[[.127,.082],[.657,.908],[1.203,1.073],[1.054,.475],[.561,.146]]);
    sail(m.glow,.096,[[.164,-.091],[.539,-.077],[.898,-.429],[.618,-.521]]);
    thread(wing,m.linen,[[s*.106,.035,.19],[s*.623,.384,.19],[s*1.201,1.116,.19]],.028);
    thread(wing,m.gold,[[s*.653,.399,.19],[s*.702,.816,.19],[s*.994,.961,.19]],.018);
    ball(wing,m.eye,s*.919,.556,.191,.074,.094,.038,12);
    const foot=bone(body,'foot'+s,s*.192,-.452,0);
    bar(foot,m.blue,[0,0,0],[s*.158,-.597,-.109],.122,.086);
    ball(foot,m.azure,s*.164,-.626,0,.197,.171,.274);
    ball(foot,m.linen,s*.164,-.714,.02,.194,.084,.282);
    ball(foot,m.gold,s*.164,-.571,.194,.119,.051,.064,12);
    const arm=bone(body,'arm'+s,s*.413,.239,.207),fore=bone(arm,'fore'+s,0,-.543,0);
    const hand=bone(fore,'hand'+s,0,-.584,0);
    ball(arm,m.azure,0,-.19,0,.189,.382,.208);
    bar(fore,m.blue,[0,.168,0],[0,-.527,0],.114,.121);
    ball(fore,m.mint,0,-.202,0,.145,.229,.158);
    rim(fore,m.gold,-.438,.146,.148,.036,0,0,16);
    ball(hand,m.mint,0,-.081,0,.184,.198,.123);
    for(let j=-1;j<=1;j++)ball(hand,m.mint,.12*j,-.251+.047*Math.abs(j),.021,.071,.166,.074,12).rotation.z=j*.196;
    ball(hand,m.mint,-s*.174,-.041,.077,.079,.131,.079,10).rotation.z=-s*.691;
  }
  ball(head,m.mint,0,0,0,.685,.626,.598,26);
  ball(head,m.blue,0,-.031,.214,.68,.519,.497,24);
  ball(head,m.black,0,-.031,.264,.65,.487,.486,24);
  for(const s of both){
    const antenna=bone(head,'antenna'+s,s*.279,.44,-.073);
    tuft(antenna,m.blue,[[0,0,0,.051],[s*.081,.339,-.061,.036],[s*.343,.584,-.104,.028]]);
    ball(antenna,m.gold,s*.343,.584,-.104,.105);
    ball(antenna,m.eye,s*.343,.617,-.042,.059,.061,.055,10);
    const eye=bone(head,'eye'+s,s*.246,.019,.692);
    eye.rotation.y=s*.334;
    tuft(eye,m.eye,[[-s*.113,-.052,0,.036],[0,.103,0,.061],[s*.114,-.052,0,.031]]);
    ball(head,m.pink,s*.359,-.152,.626,.088,.043,.032,12).rotation.y=.514*s;
    ball(head,m.azure,s*.648,0,.008,.152,.263,.283);
    ball(head,m.gold,s*.754,0,.014,.068,.184,.19);
    ball(head,m.gem,s*.812,0,.016,.036,.094,.103,12);
  }
  thread(head,m.gold,[[.769,0,.158],[.677,-.275,.481],[.381,-.322,.719]],.031);
  ball(head,m.dark,.322,-.314,.735,.117,.073,.074);
  ball(head,m.red,0,.41,.341,.694,.093,.516,24);
  ball(head,m.linen,0,.369,.346,.664,.071,.499,22);
  const post=bone(body,'letter',0,.059,1.082);
  block(post,m.linen,0,0,0,1.227,.751,.095,.037);
  for(const s of both){
    bar(post,m.wood,[s*.567,.312,.057],[0,-.073,.063],.018);
    bar(post,m.brass,[s*.554,-.309,.057],[s*.195,.011,.057],.013);
    for(let j=0;j<6;j++)block(post,j%2?m.azure:m.red,s*(.073+.087*j),-.334,.057,.041,.046,.019).rotation.z=-.392;
  }
  ball(post,m.red,0,-.064,.072,.159,.153,.061);
  star(post,m.gold,0,-.057,.139,.107);
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y=sleep?.838+.021*breath:work?1.39+.144*f:wait?1.414+.05*tap:1.426+.121*breath;
  b.body.rotation.set(sleep?.451:work?.373+.082*a:wait?-.068:0,work?.309*d*f:.12*sway,wait?-.154:work?.183:.106*sway);
  b.head.rotation.set(sleep?.488:work?-.172:wait?-.197:0,work?.218*d*a:sleep?.131:.568*d*a,sleep?.291:work?-.268:wait?.186:.086*sway);
  for(const s of both){
    const wing=b['wing'+s];
    wing.rotation.set(sleep?-.692:work?-.44:0,s*(sleep?1.154:work?.839+.602*sin(11*t):wait?.758:.686+.39*sin(5*t)),
      s*(sleep?-.479:work?.19*sin(11*t):wait?-.23+.068*tap:.086*breath));
    b['antenna'+s].rotation.z=s*(sleep?-.864:wait?.386*tap:.236*breath);
    b['eye'+s].scale.y=sleep?.097:1-.898*Math.max(0,cos(1.688*t+1.306))**98;
    b['foot'+s].rotation.x=sleep?-1.788:work?.88+.394*f*s:.262;
    if(wait&&s<0){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.715);
      b['arm-1'].rotation.z+=.11;
      b['fore-1'].scale.y=1.363;
    }else if(work||sleep){
      const goal=work?V(s*.57,.129+.166*a,1.021+.223*a):V(.178*s,-.091,.526);
      grasp(b['arm'+s],b['fore'+s],b['hand'+s],goal,V(s,-.218,.141),0,0,-s*(work?.215:1.174));
    }else b['arm'+s].rotation.z=s*(.799+.143*breath);
  }
  if(work){
    b.letter.position.set(0,.071+.166*a,1.096+.223*a);
    b.letter.rotation.x=-.406+.121*f;
  }else b.letter.scale.setScalar(.0001);
}
export const comms={height:3.646,create,pose};
