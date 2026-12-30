import {V,PI,tau,sin,cos,both,group,bone,ball,block,bar,thread,rim,plate,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function propeller(body,m,s){
  const boom=bone(body,'boom'+s,s*.69,.218,-.264);
  bar(boom,m.dark,[0,0,0],[s*.791,.364,0],.154,.088);
  bar(boom,m.steel,[0,.136,0],[s*.738,.421,0],.039);
  thread(boom,m.yellow,[[0,0,.116],[s*.313,.067,.11],[s*.67,.284,.079]],.027);
  const axle=group(boom,s*.78,.365,0);
  bar(axle,m.dark,[0,-.151,0],[0,.145,0],.145,.124,16);
  rim(axle,m.green,0,.537,.537,.063);
  rim(axle,m.dark,-.061,.523,.523,.024);
  rim(axle,m.silver,.051,.523,.523,.012);
  const rotor=bone(axle,'rotor'+s,0,.061,0);
  ball(rotor,m.steel,0,.079,0,.15,.106,.15,16);
  rim(rotor,m.yellow,.115,.141,.141,.023,0,0,16);
  for(let i=0;i<3;i++){
    const blade=group(rotor);blade.rotation.y=i*tau/3;
    ball(blade,m.shade,.279,0,.018,.214,.029,.097,12).rotation.x=.33;
    ball(blade,m.yellow,.438,0,.018,.042,.033,.061,10).rotation.x=.33;
  }
}

function create(base){
  const m={...base,green:dye(base.teal,0x52cd46),yellow:dye(base.glove,0xffcd18)};
  const root=group(),body=bone(root,'body',0,1.804,0);
  const head=bone(body,'head',0,0,.022);
  block(head,m.dark,0,0,0,1.778,.964,1.236,.238);
  block(head,m.green,0,.345,0,1.695,.483,1.162,.203);
  block(head,m.steel,0,-.387,0,1.481,.271,1.116,.131);
  for(let i=-2;i<=2;i++)block(head,m.shade,.166*i,.586,-.016,.083,.024,.653).rotation.y=.241;
  for(const s of both){
    propeller(body,m,s);
    block(head,m.yellow,s*.637,.103,.601,.313,.144,.068,.029);
    block(head,m.eye,s*.642,.103,.639,.212,.059,.023);
    for(let j=0;j<3;j++)block(head,m.black,s*.655,-.08-.061*j,.607,.162,.024,.029);
    for(let i=-1;i<=1;i++)block(head,m.shade,s*.886,.041,.156*i,.043,.294,.067,.02);
    const leg=bone(body,'leg'+s,s*.443,-.368,-.121);
    bar(leg,m.dark,[0,0,0],[s*.149,-.618,0],.087,.061);
    bar(leg,m.silver,[0,-.093,-.281],[s*.149,-.618,.184],.045);
    block(leg,m.green,s*.149,-.647,.062,.218,.154,.839,.061);
    block(leg,m.black,s*.149,-.739,.062,.211,.063,.787,.021);
    const arm=bone(body,'arm'+s,s*.692,-.14,.362);
    const fore=bone(arm,'fore'+s,0,-.573,0),hand=bone(fore,'hand'+s,0,-.509,0);
    for(const j of [arm,fore]){
      ball(j,m.shade,0,0,0,.159);
      bar(j,m.steel,[0,-.015,.133],[0,-.015,.179],.079,.064);
      bar(j,m.steel,[0,0,0],[0,-.519,0],.088,.079);
      bar(j,j===arm?m.black:m.green,[0,-.19,0],[0,-.411,0],.148,.133);
      rim(j,m.yellow,-.202,.145,.145,.024,0,0,16);
    }
    ball(hand,m.dark,0,-.056,0,.166,.166,.169);
    for(const i of both){
      const finger=bone(hand,'claw'+s+i,i*.098,-.116,0);
      plate(finger,m.steel,-.074,[[i*-.033,0],[i*.063,.037],[i*.146,-.135],[i*.041,-.269],[i*-.012,-.237],[i*.047,-.135]],.148,.014);
      ball(finger,m.brass,0,0,.085,.052,.052,.023,10);
    }
  }
  const lens=bone(head,'lens',0,.021,.581);
  const bezel=group(lens);bezel.rotation.x=PI/2;
  bar(bezel,m.black,[0,-.091,0],[0,.233,0],.507,.436,36);
  for(const [y,r,w,paint] of [[.044,.483,.053,m.shade],[.128,.46,.028,m.green],[.221,.448,.031,m.gold],[.254,.351,.034,m.steel]])rim(bezel,paint,y,r,r,w);
  for(let i=0;i<24;i++){
    const g=group(bezel);g.rotation.y=i*tau/24;
    block(g,i%6?m.steel:m.yellow,0,.251,.397,.018,.014,i%6?.031:.06);
  }
  ball(lens,m.teal,0,0,.235,.336,.336,.127,24);
  const iris=bone(lens,'iris',0,0,.348);
  ball(iris,m.gem,0,0,0,.238,.238,.035,22);
  ball(iris,m.black,0,0,.029,.154,.154,.039,20);
  ball(iris,m.eye,-.064,.075,.065,.059,.059,.021,12);
  ball(iris,m.linen,.059,-.068,.066,.028,.028,.009,8);
  const stamp=bone(body,'stamp',0,-.483,.366);
  bar(stamp,m.silver,[0,.031,0],[0,-.512,0],.096,.126,16);
  for(let i=0;i<4;i++)rim(stamp,m.brass,-.113-.078*i,.128,.128,.025,0,0,16);
  bar(stamp,m.scarlet,[0,-.398,0],[0,-.679,0],.211,.341,22);
  block(stamp,m.dark,0,-.716,0,.881,.153,.63,.052);
  block(stamp,m.red,0,-.822,0,.741,.081,.511,.036);
  const sheet=bone(body,'sheet',0,-1.378,.887);
  block(sheet,m.linen,0,0,0,1.072,.064,.792,.025);
  for(let i=0;i<4;i++)block(sheet,m.shade,-.27,.039,-.248+.129*i,.344,.008,.022);
  const tick=bone(sheet,'tick',.184,.043,.013);
  block(tick,m.green,-.115,0,.037,.197,.018,.068).rotation.y=-.83;
  block(tick,m.green,.061,0,-.033,.386,.018,.068).rotation.y=.786;
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y=sleep?1.141+.009*breath:work?1.734-.137*a:wait?1.803+.054*tap:1.873+.13*breath;
  b.body.rotation.set(sleep?0:work?.146:wait?-.114:.064*sway,work?.065*sway:wait?.041*sway:.227*d*f,wait?-.107:sleep?0:.042*sway);
  b.head.rotation.set(sleep?.483:work?.29+.161*f:wait?-.106:0,sleep?.197:wait?.312*d*a:work?.147*d*f:.522*d*a,wait?.162:.118*sway);
  b.lens.rotation.set(work?.104:wait?-.096:0,.13*d*a,.387*sway);
  b.iris.scale.y=sleep?.024:1-.875*Math.max(0,cos(1.739*t+1.037))**66;
  b.iris.position.x+=.065*d*a;
  for(const s of both){
    b['rotor'+s].rotation.y=s*(sleep?.038*breath:t*(work?18:12));
    b['boom'+s].rotation.z=s*(sleep?-.811:wait?.049+.071*tap:work?.198:.087*breath);
    if(wait&&s<0)b['boom-1'].rotation.y=-1.529;
    b['leg'+s].rotation.z=s*(sleep?0:work?.384:.172);
    for(const i of both)b['claw'+s+i].rotation.z=i*(wait&&s<0?.517+.258*tap:work?-.224:.144*breath);
    if(work)grasp(b['arm'+s],b['fore'+s],b['hand'+s],V(s*.529,-.975+.06*a,.981),V(s,-.185,.182),.114,0,-s*.198);
    else if(wait&&s<0){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.493);
      b['arm-1'].position.z+=.206;
      b['arm-1'].rotation.z+=.104;
      b['fore-1'].rotation.z+=.189;
    }else if(sleep)grasp(b['arm'+s],b['fore'+s],b['hand'+s],V(s*.302,-.724,.746),V(s,-.239,.093),0,0,-s*1.277);
    else b['arm'+s].rotation.z=s*(.542+.083*sway);
  }
  if(work){
    b.stamp.position.z=.887;
    b.stamp.scale.y=.624+.355*a;
    b.tick.scale.setScalar(f>.246?1:.0001);
  }else{
    b.sheet.scale.setScalar(.0001);
    b.sheet.position.y=-.327;
    b.stamp.scale.setScalar(sleep?.0001:.41);
  }
}
export const checker={height:3.81,create,pose};
