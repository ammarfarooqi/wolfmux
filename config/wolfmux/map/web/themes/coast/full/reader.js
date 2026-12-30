import {V,PI,tau,sin,cos,both,group,bone,ball,block,bar,thread,tuft,rim,star,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function library(body,m){
  const pack=bone(body,'pack',-.511,1.061,-.103);
  ball(pack,m.wood,0,0,0,1.071,1.011,.699,30);
  const face=group(pack);face.rotation.x=PI/2;
  rim(face,m.leather,.19,1.021,.966,.083,0,0,36);
  rim(face,m.gold,.305,.969,.911,.038,0,0,36);
  const spiral=[];
  for(let i=0;i<=45;i++){
    const a=i*.296,r=.899-.0187*i;
    spiral.push([r*sin(a),r*.944*cos(a),.701*Math.sqrt(1-(r/1.071)**2),.082-.036*i/45]);
  }
  tuft(pack,m.honey,spiral,64,10);
  for(let j=0;j<12;j++){
    const a=j*tau/12;
    ball(pack,j%3?m.brass:m.gem,.978*sin(a),.918*cos(a),.351,.048,.048,.041,10);
  }
  for(let i=-1;i<=1;i++){
    const book=group(pack,0,1.087+i*.193,0);
    book.rotation.y=i*.164;
    const cover=[m.red,m.blue,m.jade][i+1];
    block(book,m.linen,0,0,0,1.121,.142,.609,.023);
    for(const s of both){
      block(book,cover,0,s*.079,0,1.188,.043,.675,.016);
      block(book,m.gold,s*.401,0,.319,.051,.181,.051,.012);
    }
    block(book,cover,0,0,.312,1.199,.184,.064,.026);
    block(book,m.gold,0,0,.352,.51,.023,.016);
  }
  for(const s of both)block(pack,m.leather,s*.346,1.139,0,.095,.511,.749,.031);
  thread(pack,m.brass,[[-.646,.603,0],[-.772,1.046,0],[-1.212,1.127,0],[-1.317,.906,0]],.043);
  const lamp=bone(pack,'lamp',-1.317,.909,0);
  bar(lamp,m.light,[0,-.09,0],[0,-.494,0],.134,.134,8);
  for(const y of [-.081,-.503])bar(lamp,m.brass,[0,y-.061,0],[0,y+.061,0],.186,.149,8);
  for(let j=0;j<4;j++){
    const p=group(lamp);p.rotation.y=j*PI/2;
    bar(p,m.dark,[.136,-.084,0],[.136,-.506,0],.017,.017,6);
  }
}

function create(base){
  const m={...base,skin:dye(base.glove,0x70bd61),jade:dye(base.blue,0x27745a),honey:dye(base.glove,0xffbb57)};
  const root=group(),body=bone(root,'body',.105,.292,0);
  ball(body,m.jade,-.155,-.126,0,1.592,.163,.743,24);
  ball(body,m.skin,-.124,.069,0,1.472,.296,.719,24);
  for(let i=0;i<9;i++)ball(body,m.honey,-1.326+.261*i,.012,.728*Math.sqrt(1-((i-4)*.181)**2),.067,.054,.047,8);
  library(body,m);
  const neck=bone(body,'neck',.838,.12,.12);
  tuft(neck,m.skin,[[0,-.077,0,.434],[.196,.471,.094,.376],[.215,.84,.11,.339],[.125,1.179,.153,.373]],20,16);
  rim(neck,m.jade,.638,.398,.391,.097,.12).parent.position.x=.194;
  star(neck,m.gold,.186,.573,.604,.137);
  const head=bone(neck,'head',.127,1.192,.167);
  ball(head,m.skin,0,.03,0,.574,.438,.563,24);
  ball(head,m.honey,0,-.134,.189,.487,.265,.421,22);
  thread(head,m.black,[[-.211,-.104,.579],[-.062,-.172,.614],[.116,-.165,.609],[.228,-.109,.568]],.017);
  for(const s of both){
    const stalk=bone(head,'stalk'+s,s*.211,.19,.164);
    tuft(stalk,m.skin,[[0,-.066,0,.113],[s*.089,.311,.052,.081],[s*.166,.628,.114,.109]]);
    const eye=bone(stalk,'eye'+s,s*.166,.654,.114);
    ball(eye,m.linen,0,0,0,.254,.263,.243,18);
    const pupil=bone(eye,'pupil'+s,0,0,.201);
    ball(pupil,m.black,0,0,0,.153,.179,.081);
    ball(pupil,m.eye,-.042,.07,.078,.045,.049,.017,10);
    const glass=group(eye,0,0,.278);glass.rotation.x=PI/2;
    rim(glass,m.gold,0,.255,.267,.031,0,0,24);
    bar(eye,m.brass,[s*.225,0,.277],[s*.192,-.04,-.11],.022);
    const arm=bone(neck,'arm'+s,.128+s*.344,.514,.344);
    const fore=bone(arm,'fore'+s,0,-.617,0),hand=bone(fore,'hand'+s,0,-.56,0);
    for(const [j,h] of [[arm,.616],[fore,.561]]){
      ball(j,m.skin,0,0,0,.129);
      bar(j,m.skin,[0,0,0],[0,-h,0],.132,.107,14);
    }
    rim(fore,m.gold,-.436,.119,.119,.033,0,0,16);
    ball(hand,m.skin,0,-.074,0,.178,.181,.124);
    for(let j=-1;j<=1;j++)ball(hand,m.skin,.098*j,-.221+.045*Math.abs(j),.034,.065,.168,.071,12).rotation.z=.246*j;
    ball(hand,m.skin,-s*.164,-.041,.079,.074,.139,.074,12).rotation.z=-.649*s;
  }
  const book=bone(neck,'book',.087,.677,1.007);
  for(const s of both){
    const leaf=group(book);leaf.rotation.y=-s*.262;
    block(leaf,m.red,s*.376,0,.049,.745,.877,.084,.032);
    block(leaf,m.linen,s*.376,.021,-.035,.701,.784,.122,.032);
    for(const i of both)block(leaf,m.gold,s*.376,.319*i,.097,.658,.023,.016);
    star(leaf,m.gold,s*.376,0,.101,.163);
  }
  block(book,m.wine,0,0,.106,.12,.872,.137,.039);
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.neck.rotation.set(sleep?.722:work?.181:wait?-.112:.064*breath,work?-.057:wait?-.12:.187*sway,wait?.049:work?.214:sleep?.346:.111*sway);
  b.neck.position.y+=.035*breath;
  b.head.rotation.set(sleep?-.127:work?.185+.163*f:wait?-.147:0,work?.328*d*a:wait?.246*d*a:.628*d*a,-.086+.119*sway);
  b.pack.rotation.z=sleep?.148:.041*sway;
  b.lamp.rotation.z=-b.pack.rotation.z+.198*breath;
  for(const s of both){
    b['stalk'+s].rotation.z=s*(sleep?-.931:wait?.194*tap:.097*breath);
    b['stalk'+s].scale.y=sleep?.408:1;
    b['eye'+s].scale.y=sleep?.065:1-.917*Math.max(0,cos(1.517*t+1.364))**109;
    b['pupil'+s].position.x=work?.067*d*a:.021*sway;
    b['pupil'+s].position.y=work?-.065:0;
    if(wait&&s<0){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.782);
      b['arm-1'].position.z+=.452;
      b['arm-1'].rotation.z-=.165;
      b['fore-1'].scale.y=1.381;
    }else{
      const goal=work?V(.092+s*.643,.674,1.202):sleep?V(.111+.246*s,.876,.374):V(.092+.506*s,.184+.047*breath,.802);
      grasp(b['arm'+s],b['fore'+s],b['hand'+s],goal,V(s,.081,.294),0,0,work?-.115*s:-1.017*s);
    }
  }
  if(work)b.book.rotation.x=-.299+.094*a;
  else b.book.scale.setScalar(.0001);
}
export const reader={height:3.67,create,pose};
