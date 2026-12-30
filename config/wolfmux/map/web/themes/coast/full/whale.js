// Humpback proportions and hinge locations follow coast/whale.js.
import {T,PI,tau,both,group,bone,ball,block,bar,plate,surface,thread} from './forge.js';
import {armor,hub,reactor} from './beast-shapes.js';

// x, center y, dorsal and ventral radii, lateral radius
const hull = [
  [-2.29,.22,.08,.08,.12],[-1.92,.22,.62,.51,.69],[-1.45,.23,.86,.72,.95],
  [-.63,.20,1.12,.93,1.20],[.09,.13,1.29,1.10,1.33],[.76,.10,1.38,1.22,1.36],
  [1.48,.05,1.37,1.18,1.31],[2.24,.02,1.18,1.03,1.18],[2.86,-.06,.92,.81,.98],
  [3.30,-.13,.65,.60,.74],[3.55,-.23,.40,.37,.48],[3.66,-.28,.09,.14,.07],
  [3.676,-.28,.002,.002,.002]
];

const ventralJoint = [
  [-1.98,.144,.85,.824,.894],[-1.75,.150,.95,.894,.969],
  [-1.54,.175,.97,.904,1.014],[-1.32,.201,.99,.858,1.057],
  [-1.09,.215,1.01,.829,1.103]
];

const peduncle = [
  [0,.0,.94,.93,.94],[-.50,-.053,.83,.81,.82],[-1.11,-.107,.67,.646,.67],
  [-1.68,-.13,.51,.49,.52],[-2.12,-.09,.37,.35,.38],[-2.69,.101,.22,.21,.246]
].reverse();

function profile(rows, x) {
  let i=0;
  while (i<rows.length-2 && x>rows[i+1][0]) i++;
  const a=rows[i],b=rows[i+1];
  const f=T.MathUtils.clamp((x-a[0])/(b[0]-a[0]),0,1);
  return a.map((value,index)=>T.MathUtils.lerp(value,b[index],f));
}

function shellPatch(parent,paint,rows,x0,x1,a0,a1,{offset=[0,0,0],radius=1,rise=0,steps=5,sides=8}={}) {
  return surface(parent,paint,steps,sides,(u,v)=>{
    const x=T.MathUtils.lerp(x0,x1,u),angle=T.MathUtils.lerp(a0,a1,v);
    const [,cy,top,bottom,width]=profile(rows,x);
    const cos=Math.cos(angle),sin=Math.sin(angle);
    const scale=radius+rise*Math.sin(PI*u)*Math.sin(PI*v);
    return [x-offset[0],cy+cos*(cos>=0?top:bottom)*scale-offset[1],sin*width*scale-offset[2]];
  });
}

function ringPanels(body,m,from,to,light) {
  const columns=light?4:6;
  for (let i=0;i<columns;i++) {
    const x0=T.MathUtils.lerp(from,to,i/columns)+.026;
    const x1=T.MathUtils.lerp(from,to,(i+1)/columns)-.024;
    shellPatch(body,i%2?m.ocean:m.deep,hull,x0,x1,-.79,.79,{rise:.042,steps:light?3:5});
    for (const s of both) {
      shellPatch(body,i%2?m.tealPlate:m.ocean,hull,x0+.057,x1-.011,s*.82,s*1.68,{rise:.034,steps:light?3:5});
      shellPatch(body,i%2?m.silver:m.underPlate,hull,x0,x1,s*1.72,s*3.095,{rise:.022,steps:light?3:5});
      if (!light) {
        // Recessed service seams with a narrow burnished edge.
        shellPatch(body,m.dark,hull,x0+.13,x1-.06,s*1.45,s*1.50,{radius:1.04,steps:4,sides:2});
        shellPatch(body,m.underPlate,hull,x0+.15,x1-.075,s*1.43,s*1.449,{radius:1.039,steps:4,sides:2});
        const x=x1-.071, angle=1.585;
        const [,cy,top,,width]=profile(hull,x);
        ball(body,m.chrome,x,cy+Math.cos(angle)*top,s*Math.sin(angle)*width*1.032,.028,.027,.019,6);
      }
    }
  }
}

function foil(parent,paint,rows,side,light,x0=0,x1=1,radius=1) {
  return surface(parent,paint,light?8:14,light?9:16,(u,v)=>{
    const step=T.MathUtils.lerp(x0,x1,u)*(rows.length-1);
    const i=Math.min(rows.length-2,Math.floor(step));
    const [x,y,z,wide,thick]=rows[i].map((value,index)=>T.MathUtils.lerp(value,rows[i+1][index],step-i));
    const angle=tau*v;
    return [x+Math.cos(angle)*wide*radius,y+Math.sin(angle)*thick*radius,side*z];
  });
}

function face(head,m,side,light) {
  const eye=bone(head,side<0?'eyeRight':'eyeLeft',.92,.23,side*1.099);
  eye.rotation.y=side>0?.211:PI-.211;
  const cut=[[-.282,-.113],[-.349,.036],[-.184,.211],[.144,.177],[.276,.049],[.178,-.10]];
  plate(eye,m.carbon,-.041,cut,.085,.021);
  plate(eye,m.chrome,.047,cut.map(([x,y])=>[x*.803,y*.803]),.032,.015);
  plate(eye,m.eyeIce,.082,cut.map(([x,y])=>[x*.696,y*.647]),.029,.010);
  if (!light) {
    bar(eye,m.eyeArc,[-.135,.071,.119],[.131,.044,.119],.019,.016,6);
    bar(eye,m.tealPlate,[-.268,.144,.061],[.204,.208,.061],.036,.019,7);
  }
}

export function whaleShape(m,light=false) {
  const root=group();
  const body=bone(root,'body',0,0,0);
  const tail=bone(body,'tail',-1.49,.142,0);
  const fluke=bone(tail,'fluke',-2.63,.068,0);

  shellPatch(body,m.carbon,hull,-2.29,1.56,-PI,PI,{radius:.965,steps:light?14:28,sides:light?16:28});
  ringPanels(body,m,-1.59,1.535,light);
  shellPatch(body,m.carbon,hull,-1.716,-1.557,-PI,PI,
    {radius:1.015,steps:3,sides:light?16:28});
  // The belly plate bridges the hinge beneath both the tail and main hull.
  shellPatch(body,m.underPlate,ventralJoint,-1.96,-1.10,1.69,4.59,
    {radius:1.036,steps:light?8:15,sides:light?9:15});
  const dorsal=group(body);
  plate(dorsal,m.deep,-.075,[[-1.584,1.05],[-1.225,1.81],[-1.060,1.70],[-.580,1.143]],.142,.018);
  plate(dorsal,m.tealPlate,.079,[[-1.489,1.09],[-1.214,1.725],[-1.094,1.629],[-.708,1.146]],.041,.013);
  plate(dorsal,m.chrome,.128,[[-1.35,1.207],[-1.222,1.621],[-1.166,1.568],[-.882,1.207]],.012,.008);

  shellPatch(tail,m.carbon,peduncle,-2.69,.075,-PI,PI,{radius:.94,steps:light?8:16,sides:light?14:24});
  const rings=light?4:7;
  for (let i=0;i<rings;i++) {
    const x0=-2.69+i*2.55/rings+.027,x1=x0+2.55/rings-.054;
    shellPatch(tail,i%2?m.ocean:m.deep,peduncle,x0,x1,-1.92,1.92,{rise:.067,steps:light?3:5,sides:light?8:12});
    shellPatch(tail,m.underPlate,peduncle,x0,x1,1.94,4.34,{rise:.030,steps:light?3:5,sides:light?5:9});
  }

  const head=bone(body,'head',1.42,0,0);
  const jaw=bone(head,'jaw',.18,-.32,0);
  shellPatch(head,m.carbon,hull,1.41,3.676,-1.79,1.79,{offset:[1.42,0,0],radius:.97,steps:light?14:24,sides:light?11:20});
  shellPatch(head,m.ocean,hull,1.465,3.675,-.865,.865,
    {offset:[1.42,0,0],radius:1.017,rise:.023,steps:light?13:23,sides:light?10:18});
  shellPatch(jaw,m.carbon,hull,1.59,3.676,1.76,4.53,{offset:[1.60,-.32,0],radius:.974,steps:light?12:24,sides:light?12:20});
  shellPatch(jaw,m.silver,hull,1.63,3.675,1.82,4.47,{offset:[1.60,-.32,0],rise:.022,steps:light?11:23,sides:light?12:20});
  const finRows=[[0,0,0,.329,.154],[-.481,-.183,.682,.503,.143],
    [-1.407,-.294,1.381,.308,.068],[-2.202,-.171,1.611,.003,.003]];
  const flukeRows=[[0,0,0,.281,.111],[-.14,.061,.566,.583,.185],[-.392,.113,1.37,.423,.121],
    [-1.114,.267,2.119,.006,.004]];

  for (const s of both) {
    const left=s>0;
    shellPatch(head,m.tealPlate,hull,1.57,3.675,s*.90,s*1.72,
      {offset:[1.42,0,0],rise:.022,steps:light?12:22,sides:light?5:10});
    face(head,m,s,light);
    if (!light) {
      shellPatch(head,m.slate,hull,2.84,3.42,s*1.43,s*1.484,
        {offset:[1.42,0,0],radius:1.042,steps:6,sides:2});
      shellPatch(head,m.underPlate,hull,2.97,3.29,s*1.41,s*1.431,
        {offset:[1.42,0,0],radius:1.047,steps:4,sides:2});
    }
    for (let k=0;k<(light?2:4);k++) {
      const x=1.70+.26*k;
      thread(jaw,k%2?m.ocean:m.slate,[[x-1.60,-.183,s*(1.144-k*.064)],
        [x-.35-1.60,-.64,s*(.768-k*.023)],[x-.718-1.60,-.817,s*.139]],.022,8,5);
    }

    const fin=bone(body,left?'finLeft':'finRight',.134,-.155,s*1.047);
    armor(body,m.ocean,.134,-.185,s*1.221,.702,.607,.535,.386,.932);
    const axle=hub(fin,m,.119,.135,s*.329,.285,m.chrome,m.ice,left?0:PI);
    axle.rotation.x=-s*.24;
    if (!light) {
      for (const lateral of [-.165,.165]) {
        bar(fin,m.chrome,[lateral,.15,s*.096],[lateral-.25,-.027,s*.458],.041,.028,8);
      }
      bar(fin,m.dark,[.22,.108,s*.012],[.22,.108,s*.375],.091,.078,10);
    }
    foil(fin,m.carbon,finRows,s,light);
    foil(fin,m.tealPlate,finRows,s,light,.102,.924,1.055);
    if (!light) {
      bar(fin,m.chrome,[-.10,.087,s*.24],[-1.708,-.174,s*1.464],.032,.015,8);
      bar(fin,m.ice,[-.151,.088,s*.249],[-.457,-.012,s*.617],.031,.018,7);
    }
    foil(fluke,m.deep,flukeRows,s,light);
    foil(fluke,m.ocean,flukeRows,s,light,.14,.951,1.025);
    if (!light) {
      bar(fluke,m.chrome,[-.05,.162,s*.22],[-.885,.26,s*1.86],.041,.014,9);
    }
    reactor(body,m,.70,.334,s*1.281,.383,false,left?0:PI,left?'coreGlowLeft':'coreGlowRight');

    for (let i=0;i<(light?3:5);i++) {
      const x=-1.46+i*(light?.853:.49);
      const [,y,r,,z]=profile(hull,x);
      armor(body,i%2?m.ocean:m.tealPlate,x,y+r*.743,s*z*.648,.28,.19,.30,.379,.85);
      if (!light) block(body,m.ice,x,y+r*.81,s*z*.653,.129,.021,.033);
    }
    if (!light) {
      const hinge=group(tail,-2.46,.085,s*.192);
      hub(hinge,m,0,0,s*.057,.182,m.chrome,m.ice,left?0:PI);
      ball(hinge,m.steel,0,.142,s*.1,.07,.052,.063,8);
    }
  }
  return root;
}
