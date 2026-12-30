import { ball, box, drum, group, hash, hoop, rock, stick, TAU } from './forms.js';
import { ink, navy, milk, gold, ice, steel, white, red, brass, sides, eye, lens, plate, sweep } from './sculpt.js';

// All dimensions are world units. The floor and the forward axis (+Z)
// are common, but each creature has its own centre of gravity and pivots.
export function appearance(job,id){
  const seed=hash(id),variant=(seed>>>8)%3;
  const key=job+'/'+variant+'/'+(job==='builder'?seed&3:0);
  return {seed,variant,key,size:.968+.011*(seed%7)};
}

export function castMember(parent,job,id,dimmed=false){
  const {seed,size,variant}=appearance(job,id),root=group(parent),joints={};
  root.scale.setScalar(size);
  function joint(name,p,x=0,y=0,z=0,turn=0){
    return joints[name]=group(p,x,y,z,turn);
  }
  const build=cast.get(job)||crew;
  build({root,joint,variant,seed,dimmed});
  return {root,joints,seed,job};
}

function captain({root,joint,variant}) {
  const fur=[0x597696,0x83614b,0x3d475f][variant],trim=[gold,0x47e5d9,0xff765a][variant],coat=0x192c60;
  const body=joint('body',root,0,1,0);body.rotation.y=-.21;
  const tail=joint('tail',body,0,-.28,-.238);
  sweep(tail,fur,[[0,0,0,.15],[-.62,-.345,-.26,.236],[-1.021,-.218,-.16,.203],[-1.24,.132,-.09,.11]]);
  sweep(tail,milk,[[-.973,-.254,-.18,.205],[-1.224,.042,-.12,.131],[-1.225,.313,-.07,.004]]);
  for(const s of sides) {
    const leg=joint('foot'+s,root,s*.245,0,s*.097);
    stick(leg,ink,[0,.16,0],[-s*.076,.84,0],.155,.188);
    drum(leg,brass,0,.224,0,.166,.059);
    box(leg,coat,0,.109,.067,.366,.196,.518,.064);
    box(leg,gold,0,.063,.305,.31,.046,.044);
  }
  drum(body,coat,0,.081,0,.408,1.029,.277);
  drum(body,ink,0,-.205,0,.399,.139);
  box(body,trim,0,-.205,.416,.173,.143,.047);
  plate(body,milk,.298,[[-.231,.551],[.22,.551],[0,.076]]);
  for(const s of sides){
    const a=joint('arm'+s,body,s*.413,.367,0);
    ball(a,coat,0,0,0,.209,.211,.232);
    drum(a,trim,0,.131,0,.229,.082);
    for(let k=-1;k<2;k++)box(a,brass,s*.193,.026,k*.083,.043,.194,.046);
    const elbow=[s*.172,-.342,.047], hand=s>0?[.211,-.003,.535]:[.01,-.452,.255];
    stick(a,coat,[0,0,0],elbow,.151,.132);
    stick(a,coat,elbow,hand,.136,.133);
    ball(a,milk,...hand,.157);
    if(s>0){
      const scope=joint('tool',a,...hand);
      stick(scope,brass,[0,0,-.144],[.49,.484,.23],.069,.149);
      stick(scope,navy,[.21,.202,.015],[.441,.436,.202],.128,.139);
      stick(scope,ice,[.49,.484,.23],[.512,.51,.247],.118);
    }
    for(let i=0;i<3;i++)ball(body,gold,s*.128,-.101+i*.112,.368,.036);
  }
  const h=joint('head',body,0,.976,0,.367);
  for(const s of sides){
    const ear=group(h,s*.405,.267,-.106);
    ear.rotation.z=-s*.391;
    plate(ear,fur,0,[[-.22,0],[.22,0],[0,.753]],.16);
    plate(ear,0xe68068,.164,[[-.166,.038],[.166,.038],[0,.574]]);
    rock(h,milk,s*.378,-.16,.093,.293,.257,.28);
  }
  ball(h,fur,0,0,0,.56,.533,.493,16);
  for(const s of sides){
    ball(h,milk,s*.169,-.146,.372,.267,.219,.229);
    eye(h,s*.213,.041,.455,.084);
    box(h,milk,s*.217,.17,.451,.224,.052,.046).rotation.z=s*.258;
  }
  ball(h,ink,0,-.105,.597,.139,.105,.09);
  const cap=group(h,0,.446,.04);cap.rotation.z=[-.11,.12,-.189][variant];
  drum(cap,coat,0,.051,0,.464,.242,.562);
  drum(cap,trim,0,.18,0,.563,.036);
  ball(cap,ink,0,-.054,.302,.503,.044,.363);
  rock(cap,gold,0,.089,.514,.105,.132,.052);
  // Embroidered compass on the crown stays visible from the map camera.
  for(const s of sides) {
    rock(cap,coat,0,.205,s*.163,.066,.014,.21);
    rock(cap,coat,s*.138,.205,0,.176,.014,.064);
  }
  drum(cap,milk,0,.215,0,.082,.02,.08,8);
}

function mech({root,joint,variant,seed}) {
  const paint=[0xff9d12,0x16b9af,0xf45831][variant],iron=0x384966;
  const hips=joint('hips',root,0,1.09,0);
  const body=joint('body',hips,0,.174,0);
  body.rotation.z=seed&1?-.047:.046;
  for(const s of sides){
    const boot=joint('foot'+s,root,s*.46,0,s*.122);
    boot.rotation.y=s*.205;
    box(boot,ink,0,.114,0,.706,.214,.91,.078);
    box(boot,paint,0,.292,.061,.659,.305,.793,.081);
    box(boot,iron,0,.332,.447,.529,.224,.084,.033);
    for(let k=-1;k<2;k++)box(boot,milk,k*.144,.346,.502,.088,.153,.036).rotation.z=-.35;
    drum(boot,steel,0,.61,0,.163,.52);
    drum(boot,iron,0,.536,0,.235,.198);
    box(boot,ink,0,.617,.213,.346,.237,.142,.046);
    drum(body,iron,s*.5,.724,-.322,.104,.891);
    drum(body,steel,s*.5,1.155,-.322,.128,.081);
    drum(body,ink,s*.5,1.202,-.322,.091,.021);
  }
  box(hips,iron,0,0,0,1.226,.667,.802,.108);
  box(body,paint,0,.159,0,1.427,.678,.943,.134);
  box(body,ink,0,.109,.472,.814,.311,.088,.04);
  for(let k=-2;k<=2;k++)box(body,steel,k*.135,.102,.52,.071,.216,.042);
  const h=joint('head',body,0,.669,.038,seed&1?.102:-.156);
  box(h,iron,0,0,0,.967,.537,.727,.087);
  box(h,ink,0,-.003,.346,.884,.327,.125,.06);
  box(h,paint,0,.246,0,1.087,.183,.793,.069);
  for(const s of sides){
    box(h,ice,s*.196,0,.414,.236,.074,.021).rotation.z=s*.134;
    const arm=joint('arm'+s,body,s*.795,.21,0);
    ball(arm,ink,0,0,0,.328);
    box(arm,paint,s*.065,.038,0,.578,.607,.846,.115);
    box(arm,milk,s*.09,.161,.423,.339,.064,.038);
    stick(arm,iron,[s*.092,-.174,0],[s*.292,-.481,.125],.181);
    const wrist=joint('wrist'+s,arm,s*.318,-.464,.16);
    if(s<0) {
      wrist.rotation.z=-.586;
      drum(wrist,iron,0,-.114,0,.288,.476);
      drum(wrist,paint,0,-.221,0,.319,.222);
      for(const d of sides) {
        stick(wrist,steel,[d*.11,-.317,0],[d*.226,-.543,0],.093);
        stick(wrist,steel,[d*.226,-.543,0],[d*.142,-.761,0],.096,.037);
      }
    } else {
      wrist.rotation.x=-1.416;wrist.rotation.z=.288;
      drum(wrist,paint,0,-.149,0,.325,.586);
      drum(wrist,iron,0,-.424,0,.271,.206,.369);
      drum(wrist,ice,0,-.537,0,.24,.041);
      drum(wrist,steel,0,-.654,0,.107,.225,.203);
      drum(wrist,ice,0,-.803,0,.047,.113,.097);
    }
  }
  for(const s of sides){
    box(h,iron,s*.273,.34,-.045,.065,.025,.671).rotation.y=.289;
    ball(body,steel,s*.562,.309,.462,.044,.044,.022,7);
  }
  const led=group(h,seed&1?.342:-.342,.338,-.046);
  drum(led,ink,0,.041,0,.129,.087);
  ball(led,seed&1?red:ice,0,.132,0,.096,.118,.096);
  if(seed&2)for(let k=0;k<3;k++)box(body,ink,-.535+k*.089,.166,.479,.049,.202,.025).rotation.z=-.314;
}

function painter({root,joint,variant}) {
  const skin=[0xb739ec,0xde33ab,0x8848f5][variant],lip=0xff90be;
  const body=joint('body',root,0,1.01,0);
  const h=joint('head',body,0,.673,0);h.rotation.z=-.171;
  ball(h,skin,0,.066,-.126,.657,.817,.597,18);
  ball(h,skin,0,-.241,.112,.669,.432,.502,16);
  const face=joint('face',h,0,-.068,0);
  for(const s of sides){
    ball(face,milk,s*.286,0,.452,.223,.274,.177);
    eye(face,s*.279,.016,.596,s>0?.133:.109);
    for(let i=0;i<3;i++)ball(h,lip,s*(.37-.132*i),.315+.07*i,.31,.077-.013*i);
    ball(h,lip,s*.415,-.336,.453,.115,.063,.048);
  }
  hoop(face,lip,0,-.264,.597,.09,.039);
  ball(face,ink,0,-.264,.6,.076,.076,.032);
  const fins=group(h,-.024,.788,-.147);
  fins.rotation.z=[.24,-.511,.656][variant];
  const dye=[0x26ffe3,gold,0xff765a][variant];
  // A paint splash wraps around the dome, following its curvature.
  for(const [x,y,r] of [[0,.659,.144],[.201,.526,.062],[-.145,.474,.078],[.097,.372,.036]]){
    const z=.597*Math.sqrt(1-(x/.657)**2-((y-.066)/.817)**2)-.126;
    ball(h,dye,x,y,z,r,r,r*.721,8);
  }
  for(let i=-1;i<=1;i++){
    const tip=group(fins,i*.108,0,0);tip.rotation.z=-i*.559;
    ball(tip,i===variant-1?dye:lip,0,.138,0,.095,.226,.087);
  }
  for(const s of sides){
    for(const z of [-1,1]){
      const foot=joint('foot'+s+','+z,body,s*.132,-.236,z*.184);
      sweep(foot,skin,[[0,0,0,.242],[s*.177,-.482,z*.142,.185],[s*.59,-.617,z*.327,.138],
        [s*.889,-.512,z*.267,.088],[s*.838,-.346,z*.229,.043],[s*.723,-.408,z*.361,.008]],15);
    }
    for(let i=0;i<2;i++) {
      const arm=joint('arm'+s+','+i,body,s*.421,i*.326-.243,i?-.156:.123);
      const x=s*(i?.719:1.016),y=i?.729:.189;
      sweep(arm,skin,[[0,0,0,.176],[x*.4,y*.38-.14,.086,.145],[x*.866,y-.19,.147,.107],
        [x,y,.173,.095],[x-s*.043,y+.097,.344,.066],[x-s*.188,y+.021,.37,.012]]);
      for(let j=0;j<3;j++)ball(arm,lip,x*(.424+j*.164),y*(.416+j*.145)-.177,.224,.055);
      const brush=joint('brush'+s+','+i,arm,x,y,.258);
      brush.rotation.z=-s*(i?.427:1.103);
      stick(brush,ink,[0,-.211,0],[0,.435,0],.046,.065);
      drum(brush,gold,0,.424,0,.071,.179,.104,10);
      const dye=i?(s<0?0x26ffe3:gold):(s<0?0xff503b:0x47a3ff);
      ball(brush,dye,0,.58,0,.118,.171,.114);
      rock(brush,dye,-s*.033,.711,0,.08,.129,.07);
    }
  }
}

function scholar({root,joint,variant}) {
  const cape=[0x552b75,0x43379e,0x55316a][variant],rust=[0xb95332,0x97613d,0x637693][variant];
  const body=joint('body',root,0,1.02,0);
  drum(body,cape,0,-.034,0,.541,1.46,.392,10);
  drum(body,gold,0,-.698,0,.556,.079,.551,10);
  plate(body,milk,.407,[[-.329,.473],[.294,.473],[.008,-.49]]);
  for(const s of sides) {
    const foot=joint('foot'+s,root,s*.236,.145,.147);
    for(let i=-1;i<=1;i++)ball(foot,gold,i*.1,0,.107,.073,.098,.225);
    const wing=joint('arm'+s,body,s*.398,.467,0);
    wing.rotation.z=s*(s>0?1.313:.327);
    for(let i=0;i<3;i++) {
      const plume=group(wing,s*(i*.086),0,.143-i*.097);
      plume.rotation.z=s*.118*i;
      ball(plume,i===0?rust:cape,0,-.455,0,.195,.667-i*.051,.161);
      ball(plume,gold,0,-.876+i*.07,.105,.103,.088,.046);
    }
    stick(body,gold,[s*.402,.484,.279],[0,.083,.491],.063);
  }
  rock(body,ice,0,.075,.533,.118,.159,.083);
  const h=joint('head',body,0,1.055,.082);
  h.rotation.z=.153;h.rotation.x=.087;
  ball(h,rust,0,0,0,.647,.599,.58,16);
  for(const s of sides) {
    sweep(h,rust,[[s*.258,.264,.112,.249],[s*.513,.452,.066,.133],[s*.753,.786,-.132,.004]]);
    ball(h,milk,s*.265,-.041,.395,.345,.352,.203);
    ball(h,gold,s*.278,-.018,.554,.215,.217,.09);
    eye(h,s*.265,-.004,.626,.114);
    sweep(h,ink,[[s*.036,.08,.625,.062],[s*.283,.162,.619,.073],[s*.62,.278,.406,.019]]);
    hoop(h,brass,s*.281,-.048,.655,.238,.021);
  }
  for(let i=-1;i<=1;i++){
    const quill=rock(h,milk,i*.149,.424-Math.abs(i)*.05,.395,.061,.161,.043);
    quill.rotation.x=-.605;
    quill.rotation.z=-i*.405;
  }
  stick(h,gold,[0,.027,.633],[0,-.272,.683],.124,.012);
  const glass=joint('tool',body,1.146,.765,.351,.052);
  stick(glass,brass,[0,-.718,0],[0,.509,0],.076);
  hoop(glass,ink,0,.89,0,.49,.095);
  hoop(glass,gold,0,.89,.057,.467,.056);
  hoop(glass,ice,0,.89,.04,.385,.018);
  ball(glass,white,-.243,1.085,.071,.044,.132,.041).rotation.z=-.627;
}

function scanner({root,joint,variant,dimmed}) {
  const trim=dimmed?0x476053:[0x7bf641,0xf2f739,0x44f3c8][variant];
  const body=joint('body',root,0,1.568,0);
  const head=joint('head',body);
  box(head,ink,0,0,0,1.257,.621,.847,.167);
  box(head,trim,0,.237,0,1.119,.215,.794,.094);
  box(head,steel,0,-.236,0,.972,.164,.736,.076);
  lens(head,0,.012,.463,.338,trim);
  for(let i=0;i<=variant;i++)box(head,navy,(i-variant*.5)*.201,.35,0,.109,.023,.566).rotation.y=.323;
  for(const s of sides)box(head,dimmed?steel:milk,s*.465,.016,.418,.157,.077,.029);
  for(const s of sides){
    const arm=joint('arm'+s,body,s*.549,.03,0);
    stick(arm,ink,[0,.01,0],[s*.738,.265,0],.106,.139);
    stick(arm,steel,[0,.01,0],[s*.683,.279,0],.071,.082);
    const hub=joint('rotor'+s,arm,s*.729,.26,0);
    hoop(hub,ink,0,0,0,.468,.074).rotation.x=Math.PI/2;
    hoop(hub,trim,0,.047,0,.47,.033).rotation.x=Math.PI/2;
    drum(hub,steel,0,0,0,.14,.275);
    for(let i=0;i<3;i++) {
      const blade=group(hub,0,.027,0,i*TAU/3);
      ball(blade,trim,.247,0,0,.199,.035,.091);
    }
    stick(body,ink,[s*.319,-.212,0],[s*.493,-.593,0],.057);
    box(body,trim,s*.493,-.592,0,.117,.073,.462,.029);
  }
  const stamp=joint('tool',body,0,-.291,0);
  drum(stamp,steel,0,-.194,0,.094,.422);
  drum(stamp,red,0,-.403,0,.237,.287,.128);
  box(stamp,ink,0,-.585,0,.577,.123,.445,.026);
  box(stamp,red,0,-.669,0,.485,.054,.374);
}

function sentinel({root,joint,variant}) {
  const metal=[0x9fc7d6,0xd6bc8d,0x95afd6][variant], plume=[0xde264c,0xe95122,0xb70c55][variant];
  const body=joint('body',root,0,1.241,0);body.rotation.y=.201;
  const cape=joint('tail',body,0,.457,-.191);
  sweep(cape,plume,[[0,0,0,.32],[.081,-.62,-.247,.434],[.453,-1.438,-.444,.429]],10).scale.z=.63;
  for(const s of sides){
    const leg=joint('foot'+s,root,s*.259,0,s*.138);
    drum(leg,ink,0,.597,0,.137,.852,.169);
    drum(leg,metal,0,.324,0,.14,.357,.214,8);
    rock(leg,navy,0,.51,.124,.202,.217,.114);
    box(leg,navy,0,.101,.083,.394,.183,.523,.063);
    drum(leg,gold,0,.217,0,.178,.066);
    const arm=joint('arm'+s,body,s*.457,.196,0);
    stick(arm,navy,[0,0,0],[s*.097,-.524,.146],.161);
    rock(arm,metal,s*.069,.018,0,.374,.291,.392);
    drum(arm,gold,s*.078,-.116,0,.301,.066,.271,8);
    stick(arm,metal,[s*.114,-.395,.016],[s*.197,-.234,.507],.141,.172);
    ball(arm,ink,s*.19,-.231,.48,.163);
  }
  drum(body,navy,0,-.128,0,.343,.991,.485,8);
  drum(body,metal,0,.043,0,.333,.566,.567,8);
  drum(body,gold,0,-.273,0,.382,.086,.39,8);
  const h=joint('head',body,0,.788,0,-.32);
  drum(h,metal,0,-.055,0,.394,.741,.472,10);
  ball(h,metal,0,.235,0,.468,.34,.467);
  drum(h,ink,0,.047,0,.467,.176,.485,10);
  plate(h,navy,.331,[[-.374,.009],[.374,.009],[.272,-.357],[0,-.539],[-.272,-.357]],.101);
  for(let i=-2;i<=2;i++)box(h,ink,i*.102,-.166,.449,.045,.258-.033*Math.abs(i),.042);
  for(const s of sides)box(h,ice,s*.198,.051,.474,.258,.051,.035).rotation.z=s*.15;
  box(h,gold,0,.17,.484,.085,.419,.059);
  const crest=joint('crest',h,0,.499,-.063);
  sweep(crest,plume,[[0,0,0,.104],[.032,.368,-.094,.192],[.236,.472,-.471,.188],
    [.572,.257,-.611,.131],[.649,-.094,-.582,.006]]);
  const spear=joint('tool',body,-.745,-.188,.552);
  spear.rotation.z=.113;
  stick(spear,brass,[0,-1.011,0],[0,1.771,0],.05);
  stick(spear,ink,[0,1.502,0],[0,1.681,0],.112);
  rock(spear,ice,0,1.913,0,.193,.431,.125);
  const shield=joint('shield',body,.527,-.146,.614,-.14);
  for(const [c,r,z] of [[gold,1,0],[navy,.875,.062],[0x275a82,.736,.121]]) {
    plate(shield,c,z,[[-.597*r,.446*r],[0,.656*r],[.597*r,.446*r],[.454*r,-.388*r],[0,-.808*r],[-.454*r,-.388*r]]);
  }
  if(variant===0){
    rock(shield,gold,0,0,.259,.274,.457,.073);
    rock(shield,ice,0,0,.312,.14,.271,.064);
  } else if(variant===1){
    for(const s of sides)for(const y of [-.217,.074])
      stick(shield,y<0?gold:milk,[0,y+.146,.224],[s*.313,y-.061,.224],.069);
  } else {
    for(const s of sides){
      rock(shield,milk,0,s*.194,.246,.094,.259,.066);
      rock(shield,gold,s*.16,0,.246,.209,.094,.066);
    }
    ball(shield,ice,0,0,.31,.105,.105,.052,8);
  }
}

function archivist({root,joint,variant}) {
  const skin=[0x69b966,0x48b89a,0x9bc849][variant],shell=[0x99562c,0x794060,0x35627c][variant];
  const body=joint('body',root,0,.348,0);
  ball(body,0x39785a,0,-.166,0,1.291,.176,.557);
  sweep(body,skin,[[-1.418,-.166,0,.016],[-.696,.011,-.045,.334],[.266,.056,.034,.373],[.746,.352,.179,.331],[.868,.964,.27,.342]]);
  const h=joint('head',body,.888,1.071,.254,.251);
  ball(h,skin,0,0,0,.45,.324,.386);
  ball(h,0xf7d696,.013,-.109,.161,.369,.186,.262);
  sweep(h,ink,[[-.128,-.105,.411,.014],[0,-.144,.433,.021],[.174,-.093,.391,.015]]);
  for(const s of sides){
    const stalk=joint('eye'+s,h,s*.152,.168,0);
    stick(stalk,skin,[0,0,0],[s*.145,.512+s*.074,0],.082,.053);
    ball(stalk,milk,s*.145,.52+s*.074,0,.158);
    eye(stalk,s*.145-.021,.52+s*.074,.132,.083);
    hoop(stalk,brass,s*.145,.52+s*.074,.144,.165,.022);
  }
  const pack=joint('shell',body,-.314,.781,-.089,-.176);
  ball(pack,shell,0,0,0,.842,.824,.59,18);
  hoop(pack,gold,0,0,.212,.764,.086,26);
  const spiral=[];
  for(let i=0;i<=32;i++){
    const t=i*.329,r=.691-i*.02;
    spiral.push([r*Math.sin(t),r*Math.cos(t),.636-.54*r*r,.067]);
  }
  sweep(pack,[0xffd38a,0xffbdba,0x9beedc][variant],spiral,42,7);
  for(let i=0;i<8;i++){
    const a=i*TAU/8;
    ball(pack,milk,.758*Math.cos(a),.758*Math.sin(a),.292,.048,.048,.035,7);
  }
  for(let i=-1;i<=1;i++){
    const tome=group(pack,0,.866+i*.162,0,i*.127);
    box(tome,[red,navy,0x158577][(i+1+variant)%3],0,0,0,.931,.172,.552,.026);
    box(tome,milk,.009,0,.254,.817,.09,.114);
    for(const s of sides)box(tome,brass,s*.299,0,.314,.066,.173,.03);
  }
  const arm=joint('lamp',pack,-.513,.52,0);
  sweep(arm,brass,[[0,0,0,.039],[-.179,.489,0,.044],[-.559,.52,0,.036],[-.601,.272,0,.031]]);
  const lamp=group(arm,-.602,.096,0);
  drum(lamp,0xffe567,0,0,0,.151,.334,.148,8);
  for(const s of sides)drum(lamp,ink,0,s*.188,0,.196,.072,.195,8);
}

function scribe({root,joint,variant}) {
  const plumage=[0xe44053,0xd82d75,0xd04c35][variant];
  const body=joint('body',root,0,1.124,0);
  for(const s of sides) {
    const leg=joint('foot'+s,root,s*.192,0,s*.096);
    stick(leg,navy,[0,.087,0],[s*.083,.484,-.065],.048);
    stick(leg,navy,[s*.083,.484,-.065],[0,.982,0],.057,.092);
    ball(leg,gold,s*.083,.484,-.065,.074);
    for(const d of sides)stick(leg,gold,[0,.079,0],[d*.131,.049,.292],.053,.024);
  }
  ball(body,milk,.073,0,0,.459,.442,.45);
  for(let i=0;i<3;i++) {
    const tail=group(body,.158,.022,-.193-i*.096);
    tail.rotation.z=-.845+i*.226;
    ball(tail,i===1?plumage:navy,.468,0,0,.689,.141,.163);
  }
  sweep(body,milk,[[0,.142,0,.322],[-.396,.471,0,.201],[-.203,.865,-.06,.135],[-.261,1.251,.023,.144],[-.443,1.477,.085,.192]]);
  const scarf=group(body,-.314,.625,-.013);
  scarf.rotation.z=-.577;
  drum(scarf,plumage,0,0,0,.223,.164,.209);
  rock(scarf,gold,-.047,-.041,.214,.061,.096,.032);
  const h=joint('head',body,-.425,1.465,.116,-.441);
  ball(h,milk,0,0,0,.381,.338,.333);
  sweep(h,plumage,[[0,.166,0,.154],[.247,.289,-.137,.141],[.606,.352,-.26,.004]]);
  for(const s of sides) {
    eye(h,s*.166,.021,.251,.073);
    box(h,ink,s*.176,.127,.254,.167,.031,.05).rotation.z=s*.171;
  }
  sweep(h,gold,[[-.008,-.061,.236,.136],[-.33,-.118,.502,.081],[-.676,-.222,.663,.044],[-.858,-.391,.685,.005]]);
  const wing=joint('arm1',body,.243,.15,.116);
  ball(wing,plumage,.037,-.031,.211,.331,.343,.191);
  const quill=joint('tool',wing,.044,.004,.331);
  quill.rotation.z=-.55;
  stick(quill,brass,[0,-.406,0],[0,1.518,0],.026);
  for(const s of sides)for(let i=0;i<7;i++){
    const feather=group(quill,s*.102,.359+i*.164,0);
    feather.rotation.z=-s*.52;
    ball(feather,i<2?navy:i===5-variant?gold:plumage,0,0,0,.094,.224,.068);
  }
  rock(quill,gold,0,1.558,0,.068,.209,.061);
  const roll=joint('arm-1',body,-.358,.069,.181,-.431);
  stick(roll,milk,[-.258,.192,.013],[.051,-.344,.045],.134);
  stick(roll,red,[-.134,-.024,.028],[-.077,-.128,.032],.149);
}

function courier({root,joint,variant}) {
  const mint=[0x27dacd,0x3bdbfa,0x49f99e][variant],blue=0x1852c0;
  const body=joint('body',root,0,1.161,0);
  body.rotation.z=.241;
  ball(body,blue,0,0,0,.351,.609,.336);
  for(const s of sides){
    const fin=joint('wing'+s,body,s*.247,.124,-.127);
    const panel=group(fin,0,0,0,s*.196);
    plate(panel,blue,0,[[0,0],[s*.582,.806],[s*1.111,.907],[s*1.013,.329],[s*.583,-.047],[s*.853,-.452],[s*.492,-.528],[0,-.188]]);
    plate(panel,mint,.068,[[s*.111,.056],[s*.617,.733],[s*.991,.813],[s*.901,.428],[s*.529,.121]]);
    plate(panel,ice,.067,[[s*.219,-.136],[s*.436,-.091],[s*.688,-.39],[s*.512,-.424]]);
    stick(panel,white,[s*.376,.22,.162],[s*.907,.683,.162],.028,.009);
    const foot=joint('foot'+s,body,s*.143,-.387,0);
    stick(foot,ink,[0,0,0],[s*.128,-.336,-.226],.082,.051);
    ball(foot,blue,s*.129,-.366,-.243,.106,.145,.133);
    const arm=joint('arm'+s,body,s*.273,.063,.21);
    stick(arm,blue,[0,0,0],[s*.095,-.183,.143],.083);
    ball(arm,mint,s*.067,-.155,.271,.128);
  }
  box(body,milk,0,-.142,.427,.721,.443,.073);
  for(const s of sides)stick(body,blue,[s*.332,.065,.463],[0,-.182,.468],.019);
  ball(body,red,0,-.161,.477,.09,.093,.042);
  const h=joint('head',body,0,.674,0,.191);h.rotation.z=-.396;
  ball(h,mint,0,0,0,.454,.421,.386);
  ball(h,ink,0,-.012,.194,.447,.327,.269);
  for(const s of sides){
    const stalk=joint('antenna'+s,h,s*.183,.301,0);
    sweep(stalk,navy,[[0,0,0,.047],[s*.124,.364,.016,.039],[s*.34,.638,.01,.027]]);
    ball(stalk,[gold,0xff70b0,milk][variant],s*.34,.638,.01,.103);
    ball(h,0xff89ac,s*.278,-.107,.384,.069,.029,.041,7);
    sweep(h,ice,[[s*.089,-.032,.471,.029],[s*.17,.082,.45,.042],[s*.26,-.021,.394,.032]]);
  }
  const headset=group(h,0,0,.033);
  for(const s of sides){
    ball(headset,blue,s*.414,0,0,.087,.182,.192);
    ball(headset,milk,s*.486,0,0,.043,.118,.119);
  }
  const dish=joint('dish',body,.527,.77,-.343);
  dish.rotation.z=-.924;
  stick(dish,navy,[0,-.634,0],[0,0,0],.053);
  drum(dish,gold,0,0,0,.063,.248,.379);
  drum(dish,milk,0,.127,0,.383,.017);
  stick(dish,navy,[0,.132,0],[0,.419,0],.032);
  ball(dish,red,0,.421,0,.074);
}

function mechanic({root,joint,variant}) {
  const green=[0x89ca2b,0x68b930,0xb1d83f][variant],leather=0x883523;
  const body=joint('body',root,-.077,.639,0);body.rotation.z=.134;body.rotation.x=.078;
  ball(body,leather,0,0,0,.431,.422,.377);
  drum(body,navy,0,-.204,0,.407,.132,.439);
  box(body,gold,0,-.206,.424,.199,.148,.04);
  for(const s of sides) {
    const foot=joint('foot'+s,root,s*.566,0,s*.122);
    foot.rotation.y=s*.62;
    stick(foot,ink,[s*.063,.174,0],[s*.135,.442,.091],.118,.141);
    stick(foot,navy,[s*.135,.442,.091],[-s*.316,.549,0],.154,.132);
    ball(foot,steel,s*.138,.436,.162,.141);
    box(foot,leather,s*.074,.143,.129,.401,.264,.543,.087);
    const arm=joint('arm'+s,body,s*.339,.11,.039);
    const hand=s<0?[-.924,.858,.219]:[.692,-.116,.416];
    stick(arm,leather,[0,0,0],hand,.169,.121);
    ball(arm,green,...hand,.148);
    if(s===-1){
      const wrench=joint('tool',arm,...hand);
      wrench.rotation.z=.324;
      // A wide, open jaw and a ring at the butt still read at 17 px/unit.
      stick(wrench,navy,[0,-.333,0],[0,.499,0],.114);
      stick(wrench,steel,[0,.232,0],[0,1.01,0],.099);
      for(const y of [-.227,.193])drum(wrench,gold,0,y,0,.129,.082);
      hoop(wrench,steel,0,-.448,0,.132,.061,12);
      plate(wrench,steel,-.102,[[-.101,.797],[-.385,1.039],[-.385,1.342],[-.222,1.505],
        [-.222,1.131],[0,.995],[.222,1.131],[.222,1.505],[.385,1.342],[.385,1.039],[.101,.797]],.201,.021);
      box(wrench,navy,0,.629,.094,.074,.345,.023);
      ball(wrench,gold,0,.897,.121,.062,.062,.029);
    }
  }
  const h=joint('head',body,.098,.623,.148,-.267);
  h.rotation.z=-.286;
  ball(h,green,0,0,0,.562,.501,.51);
  for(const s of sides){
    const ear=joint('ear'+s,h,s*.398,.061,-.091);
    plate(ear,green,0,[[0,-.213],[s*.241,-.132],[s*1.003,.216],[s*.263,.234],[0,.138]],.095);
    plate(ear,0xc18e44,.103,[[s*.109,-.102],[s*.251,-.067],[s*.767,.177],[s*.123,.127]]);
    hoop(ear,gold,s*.343,-.083,.083,.085,.026,10);
    eye(h,s*.217,.017,.462,.079);
    box(h,ink,s*.208,.139,.454,.196,.049,.043).rotation.z=s*.29;
    lens(h,s*.225,.329,.334,.192,[gold,ice,0xff92cf][variant]);
    stick(h,milk,[s*.223,-.356,.346],[s*.19,-.196,.491],.061,.006);
  }
  sweep(h,ink,[[-.173,-.287,.424,.021],[0,-.327,.433,.027],[.217,-.206,.436,.022]]);
  rock(h,green,0,-.069,.526,.166,.125,.207);
  for(let i=0;i<4;i++){
    const g=group(h,0,.421,-i*.135+.083);
    stick(g,[0xff6022,0x48cfff,0xef3974][variant],[0,0,0],[(variant===1?.123:-.116),.438-i*.039,-.154],.126,.008);
  }
}

function crew({root,joint,variant}){
  const trim=[0x75c4e3,0xb6c8d3,0x798ab3][variant];
  const body=joint('body',root,0,1.317,0);
  const wheel=joint('wheel',root,0,.418,0);
  // A raised chassis and open hub leave daylight around the drive wheel.
  hoop(wheel,ink,0,0,0,.312,.104);
  hoop(wheel,trim,0,0,.081,.293,.041);
  stick(body,navy,[0,-.187,0],[0,-.578,0],.071);
  drum(body,trim,0,-.416,0,.114,.107);
  for(const s of sides){
    const arm=joint('arm'+s,body,s*.323,.087,0);
    arm.rotation.z=s*.477;
    box(arm,trim,0,-.108,0,.176,.423,.301,.059);
    ball(arm,ink,0,-.352,.031,.123);
  }
  box(body,trim,0,0,0,.558,.462,.451,.084);
  box(body,white,0,.034,.224,.388,.311,.127,.046);
  ball(body,navy,0,.021,.319,.088,.088,.023);
  const h=joint('head',body,0,.584,.024);h.rotation.z=.096;
  box(h,white,0,0,0,1.143,.846,.769,.141);
  box(h,ink,0,.012,.342,.931,.567,.169,.084);
  const light=[ice,0xffc047,0xa1ff80][variant];
  for(const s of sides){
    if(variant===2)box(h,light,s*.189,.032,.44,.182,.059,.047).rotation.z=-s*.426;
    else ball(h,light,s*.183,0,.422,.061,variant===1?.074:.117,.034);
    box(h,trim,s*.561,0,0,.089,.341,.344,.038);
  }
  box(h,trim,0,.415,0,.368,.045,.398,.021);
  if(variant===1)box(h,light,0,-.121,.441,.178,.045,.031);
}

const cast=new Map(Object.entries({
  lead:captain,builder:mech,designer:painter,reviewer:scholar,checker:scanner,
  security:sentinel,reader:archivist,writer:scribe,comms:courier,operator:mechanic,crew
}));
