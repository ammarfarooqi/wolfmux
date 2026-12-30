import {V,PI,cos,both,group,bone,ball,block,bar,thread,tuft,rim,plate,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function create(base){
  const m={...base,skin:dye(base.glove,0x8ecb33),lime:dye(base.glove,0xbade53),
    orange:dye(base.red,0xff651b),ear:dye(base.glove,0xb48b44)};
  const root=group(),body=bone(root,'body',0,1.049,0),head=bone(body,'head',0,.901,.078);
  ball(body,m.orange,0,.031,0,.644,.648,.563,22);
  ball(body,m.blue,0,-.076,.093,.651,.511,.531,20);
  rim(body,m.leather,-.218,.656,.591,.099,.061);
  block(body,m.brass,0,-.207,.678,.301,.207,.068,.039);
  block(body,m.dark,0,-.201,.721,.162,.101,.031,.013);
  for(const s of both){
    const foot=bone(root,'foot'+s,s*.516,.093,s*.105);
    foot.rotation.y=s*.428;
    block(foot,m.black,0,.02,.114,.619,.201,.837,.078);
    block(foot,m.leather,0,.193,.117,.603,.386,.816,.141);
    block(foot,m.shade,0,.159,.376,.611,.267,.343,.109);
    for(let i=0;i<2;i++)block(foot,m.brass,0,.328+i*.084,.203-.084*i,.424,.032,.067,.014);
    const knee=bone(foot,'knee'+s,0,.261,0);
    bar(knee,m.blue,[0,0,0],[-s*.264,.598,.012],.253,.237);
    ball(knee,m.steel,0,.154,.183,.212,.207,.11);
    thread(body,m.leather,[[s*.418,.458,-.162],[s*.387,.536,.294],[s*.304,.214,.529],[s*.278,-.225,.596]],.075);
    ball(body,m.gold,s*.314,.206,.611,.067,.069,.029,12);
    const arm=bone(body,'arm'+s,s*.564,.324,.044),fore=bone(arm,'fore'+s,0,-.672,0);
    const hand=bone(fore,'hand'+s,0,-.654,0);
    ball(arm,m.orange,0,-.171,0,.246,.339,.271,18);
    rim(arm,m.blue,-.391,.213,.228,.052);
    bar(arm,m.skin,[0,-.376,0],[0,-.747,0],.188,.16);
    ball(fore,m.skin,0,-.091,0,.189,.268,.192);
    bar(fore,m.leather,[0,-.218,0],[0,-.648,0],.219,.153,16);
    for(const y of [-.246,-.553])rim(fore,m.brass,y,.166*y+.259,.166*y+.259,.028,0,0,16);
    ball(hand,m.leather,0,-.091,0,.211,.231,.17);
    for(let j=-1;j<=1;j++){
      const finger=bone(hand,'finger'+s+j,.125*j,-.17,0);
      ball(finger,m.leather,0,-.123,.017,.086,.181,.117,12);
      ball(finger,m.brass,0,-.07,.122,.054,.059,.024,10);
    }
    ball(hand,m.leather,-s*.199,-.065,.104,.105,.172,.106,12).rotation.z=-s*.672;
  }
  ball(head,m.skin,0,0,0,.728,.684,.65,28);
  ball(head,m.lime,0,-.267,.282,.572,.347,.383,22);
  thread(head,m.black,[[-.278,-.356,.615],[-.034,-.409,.644],[.188,-.344,.652],[.299,-.247,.607]],.024);
  for(const s of both){
    const ear=bone(head,'ear'+s,s*.532,.036,-.127);
    plate(ear,m.skin,-.073,[[0,-.28],[s*.342,-.206],[s*1.045,.394],[s*.29,.323],[0,.189]],.167,.051);
    plate(ear,m.ear,.108,[[s*.171,-.158],[s*.312,-.125],[s*.849,.296],[s*.229,.207]],.046,.014);
    const hoop=group(ear,s*.412,-.191,.11);hoop.rotation.x=PI/2;
    rim(hoop,m.gold,0,.106,.129,.031,0,0,18);
    const eye=bone(head,'eye'+s,s*.281,.013,.572);
    ball(eye,m.linen,0,0,0,.184,.188,.097);
    ball(eye,m.black,-s*.021,-.013,.077,.104,.124,.071);
    ball(eye,m.eye,-.057,.025,.142,.031,.036,.013,10);
    const brow=bone(head,'brow'+s,s*.266,.169,.619);
    tuft(brow,m.blue,[[-s*.183,0,.067,.047],[0,.028,0,.07],[s*.237,.062,-.143,.008]]);
    tuft(head,m.linen,[[s*.276,-.407,.561,.086],[s*.271,-.284,.699,.056],[s*.254,-.154,.726,.006]]);
  }
  ball(head,m.skin,0,-.116,.651,.215,.17,.222,18);
  for(const s of both)ball(head,m.ear,s*.097,-.18,.839,.043,.031,.023,10);
  const cap=bone(head,'cap',0,.413,-.053);
  ball(cap,m.orange,0,.142,0,.762,.273,.678,24);
  rim(cap,m.leather,-.014,.732,.617,.086);
  bar(cap,m.gold,[-.186,.058,.648],[.186,.058,.648],.041);
  for(const s of both){
    const g=group(cap,s*.299,.067,.59);g.rotation.x=PI/2;g.rotation.z=-.256*s;
    bar(g,m.dark,[0,-.14,0],[0,.163,0],.244,.234,22);
    rim(g,m.gold,.159,.214,.214,.043,0,0,26);
    ball(g,m.teal,0,.159,0,.196,.071,.196,16);
    ball(g,m.eye,-.043,.219,-.074,.056,.017,.036,10);
  }
  for(let i=0;i<4;i++)tuft(cap,m.scarlet,[[0,.336,.229-i*.139,.129],[-.072,.54,.154-i*.147,.089],[-.162,.672-i*.031,-.082-i*.131,.004]]);
  const tool=bone(body,'tool',0,0,0);
  bar(tool,m.steel,[0,-.489,0],[0,.745,0],.098,.114,16);
  bar(tool,m.blue,[0,-.402,0],[0,.174,0],.127,.127,16);
  for(const y of [-.386,.148])rim(tool,m.gold,y,.138,.138,.031,0,0,16);
  const socket=group(tool,0,-.58,0);socket.rotation.x=PI/2;
  rim(socket,m.steel,0,.146,.146,.061,0,0,20);
  plate(tool,m.steel,-.103,[[-.109,.615],[-.392,.871],[-.392,1.162],[-.206,1.332],[-.206,.991],
    [0,.855],[.206,.991],[.206,1.332],[.392,1.162],[.392,.871],[.109,.615]],.211,.034);
  block(tool,m.shade,0,.419,.094,.066,.319,.036,.016);
  ball(tool,m.brass,0,.714,.129,.069,.069,.039,12);
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y+=.051*breath-(sleep?.399:work?.096:0);
  b.body.rotation.set(sleep?.487:work?.204+.161*a:wait?-.089:0,work?.468*d*f:.149*sway,wait?-.123:.075*sway);
  b.head.rotation.set(sleep?.474:work?.306+.095*f:wait?-.204:0,work?.277+.198*a:sleep?.188:.561*d*f,sleep?.243:work?-.233:wait?.167:.19*sway);
  b.cap.rotation.z=.091+.053*breath;
  for(const s of both){
    b['eye'+s].scale.y=sleep?.051:1-.946*Math.max(0,cos(1.637*t+1.096))**87;
    b['brow'+s].rotation.z=s*(work?.19:wait?.248+.108*tap:sleep?-.269:.132*sway);
    b['ear'+s].rotation.z=s*(sleep?-.848:work?-.286+.132*f:wait?-.649:.138*breath);
    b['knee'+s].scale.y=sleep?.487:work?.794:1;
    for(let i=-1;i<=1;i++){
      const digit=b['finger'+s+i];
      digit.rotation.z=i*(wait&&s<0?.286:.031);
      digit.rotation.x=wait&&s<0?-.064:-.891;
    }
  }
  if(wait||sleep)b.tool.scale.setScalar(.0001);
  if(wait){
    signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.529);
    b['fore-1'].scale.y=1.226;
    b['arm-1'].rotation.z+=.311;
    b.arm1.rotation.z=1.06+.081*tap;
  }else if(sleep){
    for(const s of both)grasp(b['arm'+s],b['fore'+s],b['hand'+s],V(s*.229,.117,.774),V(s,-.097,.039),0,0,-s*1.267);
  }else{
    const x=work?.676-.651*a:1.091,y=work?.419+.146*f:.082+.045*breath,z=work?1.105:.536;
    grasp(b.arm1,b.fore1,b.hand1,V(x,y,z),V(1,-.328,.271),0,0,0);
    b.tool.position.set(x,y-.119,z+.101);
    b.tool.rotation.set(work?.346+.169*f:.024,work?.598-.314*d*f:0,work?-.898+1.253*a:-.468);
    if(work)grasp(b['arm-1'],b['fore-1'],b['hand-1'],V(-.418,.186,1.125),V(-1,-.126,.113),0,0,.374);
    else b['arm-1'].rotation.z=-.978-.074*breath;
  }
}
export const operator={height:3.61,create,pose};
