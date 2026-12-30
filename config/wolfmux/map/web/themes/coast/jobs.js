import { ball, box, drum, group, hoop, rock, stick } from './forms.js';

const navy=0x1a2d4a, white=0xfff7dc, amber=0xffb328, brass=0xc97921, red=0xed433e;
const teal=0x0b9084, jade=0x2ba769, purple=0x853bc1, berry=0x9d2b4b;
const denim=0x205585, silver=0xa8c7da, sky=0x31bdec, wood=0x733c2b;
export const suits={
  lead:[0x24436d,amber], builder:[denim,amber], reviewer:[0xc61c46,white],
  security:[0x273450,red], designer:[purple,0xff78ba], reader:[0x42705b,0xffcd6a],
  writer:[berry,white], comms:[0x1465bd,sky], checker:[jade,0xf7e53c], operator:[0xe05f23,navy],
};
function band(p,c,y,r,h) {
  const v=drum(p,c,0,y,0,r,h,r,16);
  v.scale.z*=.851;
  return v;
}
function feather(p,x,y,z,angle,c) {
  const f=group(p,x,y,z);f.rotation.z=angle;
  ball(f,c,0,.311,0,.122,.326,.062);
  stick(f,brass,[0,-.133,.067],[0,.474,.067],.023,.011);
  for(let j=0;j<3;j++)stick(f,brass,[0,.139+j*.082,.067],[.076,.21+j*.088,.05],.012,.006,5);
}
function cross(p,c,x,y,z) {
  stick(p,c,[x-.127,y,z],[x-.035,y-.089,z],.037);
  stick(p,c,[x-.035,y-.089,z],[x+.123,y+.103,z],.037);
}
function padlock(p,x,y,z) {
  box(p,amber,x,y,z,.281,.221,.075);
  hoop(p,amber,x,y+.106,z,.098,.033,12);
  ball(p,navy,x,y+.012,z+.042,.039,.054,.014);
}
function letter(p,x,y,z) {
  box(p,white,x,y,z,.682,.436,.089);
  for(const s of [-1,1])stick(p,denim,[x+s*.327,y+.198,z+.047],[x,y-.051,z+.047],.019);
  ball(p,red,x,y-.021,z+.056,.073,.071,.019);
}

// Role silhouettes stay the same when the active task or model changes.
export function uniform(p,body,job) {
  const g=group(p,0,.497,.024);
  if(job==='builder') {
    ball(g,amber,0,.064,0,.713,.416,.607,16);
    band(g,brass,-.024,.755,.084);
    ball(g,amber,0,.011,.197,.811,.079,.652,16);
    for(const x of [-.206,0,.206])ball(g,x===0?0xffda56:amber,x,.163,.004,.072,.367-Math.abs(x)*.204,.586);
    box(g,navy,0,.142,.622,.365,.205,.045);
    box(g,white,0,.147,.655,.244,.116,.039);
    for(const s of [-1,1])stick(body,amber,[s*.295,.934,.184],[s*.187,.44,.343],.063);
  } else if(job==='designer') {
    g.rotation.z=.253;
    ball(g,0xb74de1,-.076,.096,0,.817,.271,.684,16);
    ball(g,purple,0,-.034,.011,.657,.167,.615,14);
    ball(g,0xff89ba,-.106,.376,0,.103,.097,.12);
    for(let j=0;j<3;j++)ball(g,[white,amber,sky][j],.117+j*.122,.177-j*.032,.628-j*.041,.069,.062,.032);
    box(body,0xff91b4,0,.615,.383,.496,.36,.063);
    for(let j=0;j<3;j++)ball(body,[teal,white,amber][j],-.136+j*.113,.616+Math.sin(j*5)*.055,.414,.053);
  } else if(job==='security') {
    ball(g,navy,0,-.058,-.092,.798,.557,.648,14);
    band(g,0x527393,-.075,.789,.147);
    band(g,silver,-.135,.8,.068);
    for(const s of [-1,1]){
      ball(g,0x465776,s*.69,-.432,-.015,.182,.39,.274);
      ball(body,silver,s*.429,.825,0,.205,.144,.263);
      ball(g,amber,s*.684,-.137,.31,.057);
    }
    for(let j=0;j<6;j++)
      ball(g,j%2?red:0xb92231,0,.459-j*.042,.264-j*.174,.116,.303,.216);
    rock(g,amber,0,-.112,.686,.148,.203,.05);
  } else if(job==='reader') {
    ball(g,0xf4ca78,0,.107,0,.699,.401,.61,14);
    band(g,wood,.056,.706,.139);
    band(g,0xffdd94,-.066,.952,.093);
    band(g,brass,-.115,.933,.029);
    ball(g,brass,0,.522,0,.076);
    stick(body,wood,[-.309,.932,.289],[.368,.354,.301],.065);
    box(body,wood,.424,.469,.155,.253,.359,.456);
  } else if(job==='writer') {
    ball(g,berry,0,.078,.04,.649,.318,.558);
    band(g,0x591c40,.002,.66,.134);
    band(g,amber,-.045,.663,.033);
    feather(g,-.416,.026,.464,.552,white);
    ball(body,white,0,.725,.395,.17,.17,.063);
    ball(body,brass,0,.763,.456,.066);
  } else if(job==='comms') {
    stick(g,navy,[-.704,-.486,-.099],[-.974,.474,-.126],.039,.029);
    ball(g,amber,-.99,.509,-.126,.127);
    for(const s of [-1,1])stick(body,white,[s*.251,.846,.311],[0,.625,.417],.054);
    const pin=group(body,0,.574,.384);pin.scale.setScalar(.52);letter(pin,0,0,0);
  } else if(job==='reviewer') {
    g.rotation.z=-.105;
    band(g,0xff2f5f,.038,.71,.174);
    // Cutaway visor with a white piping line, unlike the checker's solid cap.
    ball(g,white,0,.026,.489,.818,.065,.518,14);
    ball(g,0xfe2356,0,.059,.489,.83,.079,.528,14);
    for(const s of [-1,1])ball(g,0xe5224f,s*.656,-.164,-.161,.13,.179,.171);
    box(g,white,0,.023,.962,.358,.059,.036);
    for(const s of [-1,1])stick(body,white,[s*.271,.909,.313],[0,.67,.411],.06);
    for(const s of [-1,1])ball(body,red,s*.077,.746,.437,.102,.07,.053);
  } else if(job==='checker') {
    const patch=group(g,.048,.109,.684);
    ball(patch,white,0,0,0,.187,.187,.064);
    cross(patch,jade,0,0,.079);
    for(const x of [-.269,.269])box(body,white,x,.567,.332,.171,.185,.068);
  } else if(job==='operator') {
    ball(g,0xf2652a,0,.115,-.04,.658,.272,.574);
    band(g,red,.042,.649,.101);
    for(const s of [-1,1])ball(g,navy,s*.713,-.483,0,.158,.262,.274);
    for(const s of [-1,1])box(body,navy,s*.191,.657,.337,.102,.49,.121).rotation.z=-s*.227;
  }
}

// Only the fixed step kind reaches the model. Keep uniforms and workstations
// tied to the job, and normalise before comparing successive samples.
const stepTools=new Map([
  ['editing','pencil'],['running','terminal'],['testing','vial'],
  ['reading','book'],['searching','reviewer'],['messaging','comms'],
  ['thinking','writer'],['finished','folio'],['other','gear']
]);
const jobTools={
  lead:'folio',builder:'terminal',designer:'pencil',reviewer:'reviewer',checker:'vial',
  security:'gear',reader:'book',writer:'writer',comms:'comms',operator:'gear',crew:'terminal',
};
export function stepTool(state) {
  if(state.activity!=='working')return null;
  return stepTools.get(state.stepKind) || jobTools[state.job] || 'gear';
}

export function implement(p,kind,side) {
  const g=group(p,side*.074,0,.041);
  g.rotation.y=side*(kind==='writer'?.313:.894);
  if(kind==='pencil') {
    g.rotation.z=-side*.47;
    drum(g,amber,0,.16,0,.082,.724,.082,6);
    drum(g,white,0,-.272,0,.019,.143,.084,6);
    drum(g,navy,0,-.351,0,.002,.052,.025,6);
    drum(g,silver,0,.542,0,.089,.072);
    drum(g,red,0,.619,0,.081,.094);
  } else if(kind==='terminal') {
    box(g,denim,0,.194,0,.743,.527,.112,.043);
    box(g,navy,0,.194,.064,.651,.409,.035);
    for(const s of [-1,1])stick(g,0x74ffb9,[-.202,.203+s*.088,.093],[-.088,.203,.093],.022);
    box(g,white,.085,.119,.095,.172,.039,.022);
  } else if(kind==='vial') {
    g.rotation.z=-side*.308;
    drum(g,sky,0,.149,0,.113,.463);
    ball(g,sky,0,-.077,0,.113);
    drum(g,white,0,.457,0,.114,.156);
    drum(g,denim,0,.563,0,.151,.064);
    for(const y of [.173,.263,.353])box(g,white,-.019,y,.111,.095,.021,.014);
  } else if(kind==='book') {
    for(const s of [-1,1]) {
      const leaf=group(g,0,.214,0,-s*.387);
      box(leaf,berry,s*.181,0,0,.375,.583,.078);
      box(leaf,white,s*.172,0,.058,.324,.519,.071);
      for(const y of [-.115,0,.115])box(leaf,denim,s*.17,y,.101,.219,.026,.016);
    }
  } else if(kind==='hourglass') {
    for(const s of [-1,1]) {
      drum(g,wood,0,.212+s*.313,0,.244,.072);
      drum(g,amber,0,.212+s*.135,0,s>0?.032:.185,.274,s>0?.185:.032);
      stick(g,brass,[s*.207,-.072,0],[s*.207,.492,0],.018);
    }
  } else if(kind==='folio') {
    box(g,wood,0,.205,0,.672,.524,.153);
    box(g,white,0,.205,.058,.644,.477,.101);
    box(g,amber,0,.174,.113,.672,.461,.058);
    box(g,amber,-.191,.426,.113,.281,.085,.058);
    box(g,red,0,.19,.154,.119,.473,.024);
  } else if(kind==='gear') {
    hoop(g,brass,0,.201,0,.216,.084,14);
    for(let i=0;i<8;i++){
      const tooth=group(g,0,.201,0);
      tooth.rotation.z=i*Math.PI/4;
      box(tooth,amber,0,.299,0,.111,.125,.129);
    }
  } else if(kind==='builder') {
    stick(g,wood,[0,-.172,0],[0,.536,0],.055);
    box(g,0x45546a,0,.504,0,.488,.179,.183);
    box(g,silver,-side*.247,.504,0,.127,.224,.2);
    box(g,silver,side*.238,.451,0,.184,.116,.157).rotation.z=-side*.766;
  } else if(kind==='reviewer') {
    stick(g,wood,[0,-.109,0],[0,.346,0],.044);
    hoop(g,navy,0,.551,0,.238,.054);
    hoop(g,amber,0,.551,.019,.198,.017,12);
    ball(g,white,-.117,.621,0,.024,.073,.016).rotation.z=-.461;
  } else if(kind==='security') {
    const s=group(g,0,.217,.119);
    for(const [c,f,z] of [[amber,1,0],[denim,.81,.054]]) {
      box(s,c,0,.079,z,.644*f,.488*f,.095);
      box(s,c,0,-.163*f,z,.453*f,.453*f,.092).rotation.z=.785;
    }
    padlock(s,0,.005,.149);
  } else if(kind==='designer') {
    stick(g,wood,[0,-.187,0],[0,.369,0],.039);
    drum(g,silver,0,.386,0,.056,.175,.087);
    ball(g,0xff3974,0,.567,0,.104,.177,.091);
    rock(g,0xff3974,side*.043,.704,0,.075,.125,.066);
  } else if(kind==='reader' || kind==='lead') {
    for(const x of (kind==='lead'?[-.117,.117]:[0])) {
      const t=group(g,x,.239,0);t.rotation.x=.58;
      drum(t,kind==='lead'?navy:brass,0,0,0,.094,.375,.135,10);
      drum(t,amber,0,.203,0,.141,.079,.141,12);
      drum(t,sky,0,.248,0,.101,.019);
    }
  } else if(kind==='writer')feather(g,0,.056,0,-side*.453,white);
  else if(kind==='comms') letter(g,0,.169,0);
  else if(kind==='checker') {
    box(g,wood,0,.166,0,.507,.659,.103);
    box(g,white,0,.166,.059,.434,.599,.029);
    box(g,amber,0,.469,.081,.205,.089,.081);
    cross(g,jade,0,.241,.087);
    for(const y of [.012,.076])box(g,denim,0,y,.079,.277,.023,.017);
  } else if(kind==='operator') {
    stick(g,silver,[0,-.176,0],[0,.448,0],.069);
    for(const s of [-1,1]) {
      stick(g,silver,[0,.381,0],[s*.155,.491,0],.072);
      stick(g,silver,[s*.155,.489,0],[s*.164,.678,0],.072,.051);
    }
  }
}

export function specialty(p,job) {
  if(job==='designer') {
    const canvas=group(p,0,.08,.238);canvas.rotation.x=.227;
    box(canvas,wood,0,.389,0,.939,.719,.091);
    box(canvas,white,0,.389,0,.879,.656,.109);
    for(const s of [-1,1]) {
      ball(canvas,amber,-.201,.503,s*.064,.109,.109,.018);
      box(canvas,teal,.122,.293,s*.062,.318,.318,.027).rotation.z=.785;
      box(canvas,sky,-.143,.239,s*.062,.242,.242,.026).rotation.z=.785;
      box(canvas,white,0,.108,s*.081,.77,.102,.023);
    }
    ball(p,0xf5c68a,0,.053,-.154,.493,.046,.203);
    for(let j=0;j<5;j++)ball(p,[red,amber,sky,teal,purple][j],-.339+j*.167,.102,-.165,.068,.029,.065);
  } else if(job==='comms') {
    for(let j=0;j<3;j++){
      const mail=group(p,-.201+j*.135,.087+j*.082,-.056,j*.334);
      mail.rotation.x=-Math.PI/2;
      letter(mail,0,0,0);
    }
    box(p,denim,.384,.287,.159,.327,.591,.221);
    stick(p,navy,[.459,.545,.137],[.461,.903,.137],.026);
    for(const y of [.173,.253,.333])box(p,white,.387,y,.275,.189,.024,.017);
  } else if(job==='checker' || job==='reviewer' || job==='writer') {
    for(let j=0;j<3;j++){
      const sheet=group(p,.02*j,.021+j*.033,0,j*.083);
      box(sheet,white,0,0,0,.749,.032,.59);
      if(j===2)for(let i=0;i<5;i++)box(sheet,navy,-.073,.021,-.188+i*.086,.452,.012,.024);
    }
    if(job==='checker') {
      drum(p,red,.451,.177,.179,.161,.112);
      drum(p,wood,.451,.306,.179,.067,.174);
      ball(p,red,.451,.411,.179,.133,.093,.128);
    } else if(job==='writer') {
      for(const z of [-.278,.278])stick(p,white,[-.42,.154,z],[.482,.154,z],.074);
      drum(p,navy,-.498,.159,.051,.111,.244,.081);
      drum(p,amber,-.498,.29,.051,.084,.052);
    } else for(const i of [-1,0,1])box(p,[red,amber,teal][i+1],.372,.099,.141*i,.216,.045,.075);
  } else if(job==='security') {
    const lock=group(p,0,.451,.448);
    ball(lock,navy,0,0,-.031,.344,.337,.053);
    padlock(lock,0,-.049,.036);
  } else if(job==='reader') {
    for(let j=0;j<2;j++) {
      const spine=group(p,-.451,.115+j*.159,.135,(j-.5)*.204);
      box(spine,j?teal:berry,0,0,0,.359,.141,.507);
      box(spine,white,0,.004,.032,.339,.084,.463);
    }
  } else if(job==='lead') {
    drum(p,brass,.398,.164,.172,.224,.079);
    drum(p,white,.398,.214,.172,.189,.027);
    stick(p,red,[.371,.239,.217],[.462,.239,.033],.047,.011);
  }
}
