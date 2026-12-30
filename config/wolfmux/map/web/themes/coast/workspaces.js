import { ball, box, drum, group, hoop, stick, TAU } from './forms.js';

const blue=0x164664, slate=0x263a54, oak=0xb66133, wood=0x763721, gold=0xffae27;
const silver=0x99b5c5, ivory=0xffefc7, grass=0x63b941, sea=0x34b3bd;
const red=0xe95645, violet=0x8c50b8;

function bench(p,r,operator) {
  const side=operator?red:blue;
  for(const x of [-1,1]) {
    box(p,slate,x*r*.73,.368,0,.155,.729,r*1.517);
    box(p,side,x*r*.73,.363,r*.764,.252,.609,.149);
    for(const j of [0,1])box(p,silver,x*r*.73,.202+j*.273,r*.849,.115,.068,.047);
  }
  box(p,side,0,.392,0,r*1.51,.532,r*1.478);
  for(let i=0;i<2;i++){
    box(p,slate,0,.29+i*.242,r*.74,r*1.224,.216,.115);
    box(p,silver,0,.307+i*.242,r*.816,.541,.057,.071);
  }
  box(p,slate,0,.635,0,r*2,.218,r*2,.091);
  box(p,operator?0xf0893b:0xe9aa56,0,.753,0,r*2.014,.066,r*2.014);
  box(p,blue,0,.788,0,1.372,.017,1.181);
  for(let j=-2;j<=2;j++){
    box(p,sea,j*.201,.8,0,.013,.008,1.144);
    box(p,sea,0,.8,j*.201,1.321,.008,.013);
  }
  // A red cast-iron vise clamps the front edge, out of reach of the keyboards.
  const vise=group(p,r*.596,.754,r*.92);
  box(vise,red,0,-.015,0,.413,.189,.397);
  for(const z of [-.179,.174])box(vise,silver,0,.149,z,.395,.147,.096);
  stick(vise,slate,[0,0,.12],[0,0,.492],.064);
  stick(vise,silver,[-.143,-.163,.453],[.143,.192,.453],.033);
  for(const side of [-1,1])ball(vise,slate,side*.142,side*.186,.453,.054);
}
function studio(p,r) {
  for(const s of [-1,1]) {
    const a=s*r*.694;
    for(const d of [-1,1])stick(p,oak,[a,.04,d*r*.853],[a,.688,d*r*.428],.091);
    box(p,violet,a,.349,0,.138,.128,r*1.379);
  }
  box(p,violet,0,.643,0,2*r,.184,1.937*r,.072);
  box(p,ivory,0,.733,0,2.049*r,.088,1.98*r,.039);
  for (let i=0;i<5;i++) {
    const x=(i-2)*.226;
    const c=[red,gold,grass,sea,violet][i];
    drum(p,c,x,.874,r*.853,.101,.211,.114,10);
    drum(p,ivory,x,.992,r*.853,.115,.037,.116,10);
    drum(p,c,x,1.016,r*.853,.087,.024,.087,10);
  }
  for(const x of [-1,1]) {
    const roll=group(p,x*r*.758,.871,r*.764,Math.PI/2);
    stick(roll,ivory,[0,0,-.358],[0,0,.358],.103);
    stick(roll,oak,[0,0,-.379],[0,0,-.321],.061);
    stick(roll,red,[0,0,-.036],[0,0,.039],.11);
  }
}
function archive(p,r,kind) {
  const trim=kind==='reviewer'?0xc72349:kind==='checker'?0x149c5a:0x1a7478;
  box(p,wood,0,.372,0,1.875*r,.669,r*1.698);
  box(p,oak,0,.107,0,1.94*r,.154,r*1.781);
  box(p,trim,0,.649,0,2*r,.142,r*1.895);
  box(p,0xf5bf71,0,.74,0,2.038*r,.075,r*1.946);
  box(p,trim,0,.776,0,1.761*r,.011,r*1.708);
  for(let j=-5;j<=5;j++){
    const y=.317+.055*Math.cos(j);
    box(p,[red,blue,ivory,trim,gold][(j+5)%5],j*.157*r,y+.045,.861*r,.142*r,2*y-.282,.218);
    box(p,gold,j*.157*r,.263,.861*r+.113,.119*r,.028,.018);
  }
  for(const side of [-1,1]) {
    box(p,oak,side*.937*r,.361,.876*r,.116,.424,.14);
    box(p,gold,side*.937*r,.676,.946*r,.132,.08,.033);
  }
}
function watch(p,r) {
  drum(p,slate,0,.321,0,r*.813,.542,r*.759,8);
  drum(p,blue,0,.551,0,r*.881,.165,r,8);
  drum(p,silver,0,.671,0,r,.143,r,8);
  drum(p,slate,0,.752,0,r*.965,.044,r*.965,8);
  for(let j=0;j<8;j++){
    const g=group(p,0,0,0,(j+.5)*TAU/8);
    box(g,blue,0,.394,r*.715,r*.521,.263,.108);
    box(g,sea,0,.407,r*.783,r*.343,.05,.06);
    for(const s of [-1,1])ball(g,gold,r*.281*s,.665,r*.934,.043);
  }
  hoop(p,sea,0,.783,0,r*.791,.023).rotation.x=Math.PI/2;
}
function chart(p,r) {
  drum(p,wood,0,.103,0,r*.635,.173,r*.609,12);
  drum(p,blue,0,.402,0,r*.497,.469,r*.525,12);
  drum(p,gold,0,.554,0,r*.548,.078,r*.548,12);
  drum(p,wood,0,.673,0,r,.162,r,24);
  drum(p,gold,0,.743,0,r*1.008,.048,r*1.008,24);
  drum(p,blue,0,.774,0,r*.958,.021,r*.958,24);
  drum(p,sea,0,.788,0,r*.736,.011,r*.736,24);
  for(let j=0;j<16;j++) {
    const g=group(p,0,0,0,j*TAU/16);
    box(g,ivory,0,.794,r*.837,j%4?.033:.073,.013,j%4?.095:.204);
    if(j%2===0)ball(g,gold,0,.683,r,.055);
  }
  for(const [x,z,w] of [[-.249,.55,.211],[.116,.347,.159],[.184,.459,.11],[.332,.609,.083]]) {
    ball(p,ivory,x,.798,z,w,.014,w*.596);
    ball(p,grass,x,.814,z,w*.808,.016,w*.465);
  }
}

// A shared station follows the most represented job. Each crew member also
// keeps a personal tool, so a specialist remains legible at a mixed table.
export function workspace(p,r,jobs) {
  const tally=new Map();
  for(const job of jobs)if(job && job!=='crew')tally.set(job,(tally.get(job)||0)+1);
  const primary=[...tally].sort((a,b)=>b[1]-a[1])[0]?.[0];
  if(primary==='builder'||primary==='operator')bench(p,r,primary==='operator');
  else if(primary==='designer')studio(p,r);
  else if(primary==='security')watch(p,r);
  else if(primary==='lead')chart(p,r);
  else if(primary)archive(p,r,primary);
  else return false;
  return true;
}
