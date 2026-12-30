import { implement, specialty, suits, uniform } from './jobs.js';
import { ball, box, drum, group, hash, hoop, rock, stick, TAU } from './forms.js';

const ink = 0x182539, milk = 0xfff3d4, gold = 0xffb838, leather = 0x733522;
const furs = [
  [0xe47831,0x8a3824], [0x7286a2,0x243954], [0xb76845,0x592d28],
  [0x465576,0x17253f], [0xf5c777,0xb86834], [0xe9e5dc,0x82889d],
  [0xae684f,0x502934], [0xce5230,0x762031],
];
const coats = [0x177586,0xe65134,0x2360af,0x448465,0x8746a0,0xf2a627,0x193557];
const signals = { blocked:0xff4326, approval:0xffae14, review:0x9658ee, working:0x00d7ac };

function ear(p, side, fur, dark, long) {
  const e = group(p,side*.45,.38,0);
  e.rotation.z = -side*(long ? .16 : .32);
  // Two uneven tapers leave a dark margin around the warm inside.
  drum(e,dark,0,.29,0,.32,.79,.045,5).scale.z *= .61;
  drum(e,fur,0,.14,.015,.344,.48,.125,5).scale.z *= .61;
  drum(e,0xec8a76,0,.245,.119,.224,.53,.018,5).scale.z *= .45;
}
function cap(p) {
  const hat = group(p,0,.55,.03);
  hat.rotation.x = -.14;
  drum(hat,ink,0,.075,0,.555,.205,.677,20).scale.z *= .85;
  drum(hat,milk,0,.235,0,.69,.16,.595,20).scale.z *= .86;
  drum(hat,gold,0,.06,0,.58,.042,.59,20).scale.z *= .88;
  ball(hat,ink,0,-.015,.46,.58,.055,.32,16);
  ball(hat,gold,0,.19,.565,.106,.114,.036);
  for (const s of [-1,1]) stick(hat,gold,[s*.08,.175,.559],[s*.255,.233,.521],.028,.051);
}
function headwear(p,kind,coat,dark) {
  if(kind===0) return cap(p);
  if(kind===1) {
    for(const s of [-1,1]) {
      ball(p,ink,s*.72,0,0,.157,.293,.252);
      ball(p,coat,s*.813,.015,0,.101,.208,.18);
      ball(p,gold,s*.898,.025,0,.038,.097,.076);
    }
    hoop(p,ink,0,-.01,-.045,.731,.061);
    stick(p,ink,[-.8,-.04,.14],[-.62,-.24,.61],.03);
    ball(p,ink,-.59,-.24,.625,.109,.059,.058);
  } else if(kind===2 || kind===5) {
    const g = group(p,0,kind===2?.057:.439,kind===2?.572:.516);
    if (kind===5) g.rotation.x=-.62;
    for (const s of [-1,1]) {
      hoop(g,kind===2?ink:leather,s*.294,0,0,.227,kind===2?.033:.061);
      if(kind===5) {
        ball(g,0x1c5265,s*.294,0,0,.22,.22,.068);
        hoop(g,gold,s*.294,0,.051,.203,.027);
        ball(g,milk,s*.294-.054,.085,.056,.087,.029,.02).rotation.z=.66;
      }
      stick(g,ink,[s*.512,.02,0],[s*.703,.017,-.397],.028);
    }
    stick(g,ink,[-.07,.016,0],[.07,.016,0],.036);
  } else if(kind===3) {
    const g = group(p,0,.51,.067);
    g.rotation.z=.18;
    ball(g,coat,0,.047,0,.648,.262,.519,16);
    ball(g,coat,-.121,.204,.033,.12,.135,.14);
    ball(g,gold,.15,.065,.509,.067,.078,.03);
    ball(g,coat,.06,-.031,.49,.49,.06,.273,14);
  } else if(kind===4) {
    const g = group(p,-.075,.5,.06);
    g.rotation.z=.18;
    ball(g,coat,0,.094,0,.602,.32,.493,14);
    drum(g,coat,0,.011,0,.63,.16,.61,20).scale.z*=.88;
    drum(g,milk,0,-.014,0,.642,.042,.634,20).scale.z*=.88;
    ball(g,milk,-.12,.407,0,.165,.145,.152);
  } else {
    for(let i=0;i<3;i++) rock(p,dark,.112*i-.165,.56,.165,.135,.243,.147).rotation.z=.6-.36*i;
  }
}
export function wolf(parent,agent,state,sideOfTool=1) {
  const seed = hash(agent.id);
  const attention=state.attention || state.activity;
  const asleep=state.activity==='asleep';
  const quiet=state.activity==='quiet'||state.activity==='still';
  const [fur,dark] = furs[seed%furs.length];
  const lead=agent.kind==='lead', job=lead?'lead':state.job || 'crew';
  const [coat,trim]=suits[job] || [coats[(seed>>>9)%coats.length],seed%3?gold:0xff673d];
  const body = group(parent);
  const feet=[];
  const tail = group(body,.06,.38,-.32);
  tail.rotation.y = (seed&16 ? 1 : -1)*.93;
  stick(tail,dark,[0,0,0],[0,.13,-.58],.128,.261);
  stick(tail,fur,[0,.129,-.56],[0,.335,-.91],.266,.217);
  stick(tail,milk,[0,.335,-.91],[0,.612,-1.157],.217,.037);
  for (const s of [-1,1]) {
    const foot=group(body,s*.245,0,0);
    feet.push(foot);
    ball(foot,ink,0,.254,.092,.222,.245,.258);
    ball(foot,leather,s*.012,.117,.165,.212,.12,.247);
    ball(foot,ink,s*.012,.064,.166,.219,.065,.25);
  }
  drum(body,coat,0,.67,0,.493,.665,.39,14).scale.z*=.83;
  drum(body,ink,0,.375,0,.505,.102,.494,14).scale.z*=.83;
  box(body,gold,0,.39,.416,.164,.102,.025);
  box(body,milk,0,.669,.368,.066,.422,.027);
  for (let i=0;i<2;i++) ball(body,gold,.117,.553+i*.14,.374,.034);
  if(lead) for (const s of [-1,1]) ball(body,gold,s*.406,.88,0,.17,.085,.252);
  ball(body,trim,0,.96,0,.533,.188,.479);
  stick(body,trim,[-.202,1,.339],[-.428,.592,.374],.131,.094);
  const p = group(body,0,1.541,.014);
  p.rotation.x=asleep ? .294 : quiet ? -.141 : state.activity==='working' ? .034 : -.114;
  p.rotation.z=((seed>>>5)%7-3)*.026;
  if(asleep || quiet) {
    // Settle onto a stool. The boots project forward, with the hips
    // lower than the standing pose. Only sleepers close their eyes.
    body.position.z=asleep ? -.054 : -.128;
    body.scale.y=asleep ? .83 : .917;
    body.rotation.x=asleep ? .146 : -.112;
    if(asleep)p.rotation.z=.209;
    for(const foot of feet)foot.position.z=.21;
    drum(parent,leather,0,.172,-.184,.414,.341,.315,10);
  }
  const kind={lead:0,comms:1,reviewer:2,reader:2,checker:3,operator:5}[job];
  for (const s of [-1,1]) ear(p,s,fur,dark,seed%2);
  ball(p,fur,0,.02,0,.749,.64,.595,18);
  for (const s of [-1,1]) {
    rock(p,fur,s*.595,-.168,.029,.276,.201,.316).rotation.z=-s*.31;
    ball(p,milk,s*.313,-.252,.207,.368,.275,.342,12);
    ball(p,milk,s*.29,.239,.487,.111,.049,.043).rotation.z=s*.225;
    if(asleep){
      ball(p,ink,s*.304,.026,.543,.11,.028,.039).rotation.z=s*.16;
    } else {
      ball(p,ink,s*.304,.041,.537,.083,.124,.056,12);
      ball(p,0xffffff,s*.304-.02,.087,.584,.028);
    }
    ball(p,0xf6987b,s*.477,-.134,.491,.091,.042,.033);
  }
  ball(p,milk,0,-.178,.51,.308,.227,.26,14);
  for(const s of [-1,1]) {
    ball(p,ink,s*.062,-.227,.747,.072,.026,.019).rotation.z=.36*s;
    ball(p,leather,s*.16,-.143,.738,.015);
  }
  ball(p,ink,0,-.071,.742,.139,.09,.073,12);
  ball(p,0x687692,-.035,-.035,.798,.046,.015,.012);
  if(kind!=null)headwear(p,kind,coat,dark);
  else if(job==='crew')headwear(p,agent.id==='human'?5:6,coat,dark);
  uniform(p,body,job);
  const joints=[];
  const instrument=state.instrument || job;
  let tool=null;
  for (const side of [-1,1]) {
    const raised = ['approval','blocked'].includes(attention) && side===1;
    const arm = group(body,side*.397,.828,.01);
    const holding=!asleep && instrument!=='crew' && side===sideOfTool && !['approval','blocked'].includes(attention);
    const calm=quiet||asleep||state.activity==='unknown';
    arm.rotation.x=raised?-2.45:holding?(calm?-.998:-1.626):calm?-.376:-1.15;
    arm.rotation.z=side*(raised?.67:holding?.448:.205);
    drum(arm,coat,0,-.172,0,.169,.418,.146,10);
    ball(arm,coat,0,.004,0,.15);
    drum(arm,trim,0,-.361,0,.168,.093,.175,10);
    ball(arm,fur,0,-.469,0,.144,.162,.139);
    if(holding) {
      const hand=group(arm,0,-.469,0);
      hand.quaternion.copy(arm.quaternion).invert();
      tool=hand;
      implement(hand,instrument,side);
    }
    if (raised) {
      stick(arm,leather,[0,-.466,0],[0,-1.094,0],.028);
      const badge = group(arm,0,-1.16,0);
      badge.quaternion.copy(arm.quaternion).invert();
      ball(badge,signals[attention],0,0,0,.276,.276,.097,12);
      box(badge,milk,0,.05,.092,.065,.165,.028);
      ball(badge,milk,0,-.105,.094,.04);
    }
    joints.push(arm);
  }
  return {body,head:p,joints,tail,feet,tool,side:sideOfTool};
}

function laptop(p,work,lit) {
  const bg=lit ? 0x113d61:0x253349;
  box(p,ink,0,.027,0,1.024,.06,.669,.026);
  for(let i=0;i<4;i++) box(p,0x7993a9,0,.065,.2-i*.097,.795,.01,.048);
  const panel = group(p,0,.061,.303);
  panel.rotation.x=.19;
  box(panel,ink,0,.365,0,1.082,.73,.079,.036);
  box(panel,bg,0,.365,-.043,.976,.612,.018);
  ball(panel,milk,0,.367,.043,.114,.125,.018);
  for(const s of [-1,1]) rock(panel,milk,s*.077,.459,.043,.047,.077,.018);
  if(work==='design') {
    box(panel,0x46c9eb,-.183,.38,-.059,.512,.404,.01);
    ball(panel,0xffcc74,-.259,.422,-.067,.116,.116,.012);
    for(let i=0;i<3;i++) box(panel,[0xf4694a,0xffbe56,0x59e9cf][i],.268,.533-.15*i,-.06,.222,.111,.01);
  } else {
    for(let i=0;i<6;i++) {
      const w=.17+(i*7%5)*.071, x=-.405+(i%3)*.091;
      box(panel,[0x6debd6,0xffc56a,0xffffff][i%3],x+w/2,.562-i*.08,-.059,w,.033,.009);
      box(panel,0x79a9ef,x+w+.085,.562-i*.08,-.059,.109,.033,.009);
    }
  }
}
function book(p,work) {
  for (const s of [-1,1]) {
    const page=group(p,s*.265,.07,0);
    page.rotation.z=s*.15;
    box(page,leather,0,0,0,.544,.056,.71);
    box(page,milk,0,.054,0,.516,.087,.671);
    for(let i=0;i<5;i++) box(page,0x806b62,-.023,.103,-.206+i*.099,i===4?.233:.369,.008,.024);
  }
  if(work==='review' || work==='reading') {
    hoop(p,ink,-.11,.266,.076,.194,.032).rotation.x=1.15;
    stick(p,leather,[.033,.275,-.043],[.289,.33,-.344],.047);
  } else stick(p,gold,[.044,.195,.138],[.404,.27,-.304],.041);
}
export function desk(p,{work,activity,secure,job,attention}) {
  const item=group(p,0,.775,1.064);
  const signal=attention||activity;
  drum(item,ink,-.577,.044,0,.116,.081);
  drum(item,activity==='asleep'?0x374151:signals[signal]||0xc1c8bd,-.577,.094,0,.091,.038);
  if(!job || job==='crew')return item;
  if(['reviewer','writer','checker','comms','designer'].includes(job)) {
    specialty(item,job);
  } else if(job==='reader'||job==='lead') {
    book(item,'writing');
    specialty(item,job);
  } else if((job==='builder' || job==='security') && ['quiet','still','asleep','unknown'].includes(activity)) {
    box(item,ink,0,.066,0,1.003,.106,.644,.041);
    box(item,0x557994,0,.122,0,.974,.027,.608);
    ball(item,milk,0,.148,0,.128,.018,.099);
  } else if(job==='operator') {
    for(const s of [-1,1]) {
      drum(item,ink,s*.235,.079,.01,.201,.14,.201,8);
      drum(item,gold,s*.235,.162,.01,.106,.062,.106,6);
    }
    stick(item,leather,[-.394,.084,-.279],[.21,.098,-.279],.05);
  } else {
    laptop(item,work,activity==='working');
    if(job==='security')specialty(item,job);
  }
  if(secure && job!=='security') {
    box(item,gold,.543,.183,.29,.201,.181,.086);
    hoop(item,gold,.543,.271,.29,.066,.022);
    ball(item,ink,.543,.203,.339,.033);
  }
  if (signal==='review') {
      stick(item,ink,[-.577,0,0],[-.577,.94,0],.021);
      box(item,signals.review,-.416,.811,0,.312,.235,.038);
      stick(item,milk,[-.5,.809,.025],[-.449,.764,.025],.016);
      stick(item,milk,[-.449,.764,.025],[-.355,.861,.025],.016);
  }
  return item;
}
export function table(p,r) {
  for(let i=0;i<4;i++) {
    const t=group(p,0,0,0,(i+.5)*TAU/4);
    stick(t,leather,[0,.035,r*.854],[0,.67,r*.65],.097,.125);
  }
  drum(p,leather,0,.581,0,r*.932,.153,r*.966,24);
  drum(p,0xd17c3d,0,.692,0,r,.14,r,24);
  drum(p,0xffc373,0,.757,0,r*.979,.03,r*.979,24);
  for(let i=-3;i<=3;i++) {
    const z=i*r*.257;
    box(p,0xc17a44,0,.774,z,Math.sqrt(r*r*.955-z*z)*2,.004,.014);
  }
  drum(p,0x8a4d2a,0,.796,0,.213,.052);
  drum(p,gold,0,.835,0,.151,.038);
}
