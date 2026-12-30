import {V,PI,sin,cos,both,group,bone,block,ball,bar,shell,rim,thread,tuft,star,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function feather(p,m,x,y,z,length,r,width){
  const f=group(p,x,y,z);
  f.rotation.z=r;
  ball(f,m,0,-length*.383,0,width,length*.517,.098,14);
  tuft(f,m,[[0,-length*.811,0,width*.749],[.031,-length*.89,0,width*.491],
    [.004,-length,0,.007]],7,7).scale.z=.616;
  return f;
}
function circle(parent,mat,x,y,z,size,width){
  const frame=group(parent,x,y,z);
  frame.rotation.x=PI/2;
  rim(frame,mat,0,size,size,width,0,0,36);
}
function face(h,m){
  ball(h,m.rust,0,0,0,1.023,.947,.802,36);
  for(const s of both){
    const ear=bone(h,'tuft'+s,s*.596,.454,.047);
    tuft(ear,m.rust,[[0,0,0,.361],[s*.231,.214,-.026,.217],[s*.446,.536,-.111,.079],
      [s*.517,.718,-.13,.003]],16);
    tuft(ear,m.amber,[[s*.023,.117,.276,.104],[s*.213,.246,.152,.074],[s*.406,.539,-.034,.002]],11);
    for(let i=0;i<3;i++)feather(h,i===1?m.amber:m.rust,s*(.829-.051*i),.139-i*.135,.016,.423,s*(.933-i*.097),.122);
    const mask=group(h,s*.403,-.071,.471);
    mask.rotation.y=s*.19;
    ball(mask,m.cream,0,0,0,.536,.562,.273,24);
    ball(mask,m.amber,0,-.052,.241,.321,.33,.128,24);
    const eye=bone(mask,'eye'+s,0,-.024,.32);
    const pupil=bone(eye,'pupil'+s,0,0,0);
    ball(pupil,m.black,-s*.034,0,.009,.232,.262,.094,22);
    ball(pupil,m.eye,-.061,.096,.087,.071,.082,.034);
    ball(pupil,m.linen,.076,-.098,.094,.031,.031,.019);
    const brow=bone(mask,'brow'+s,0,.219,.328);
    tuft(brow,m.umber,[[-s*.348,-.079,.021,.032],[-s*.147,.009,.007,.101],
      [s*.152,.069,-.018,.098],[s*.542,.202,-.191,.004]],14);
    circle(mask,m.brass,0,-.064,.396,.357,.041);
    circle(mask,m.gold,0,-.064,.437,.358,.019);
    ball(mask,m.gold,s*.365,-.034,.401,.059,.073,.039);
    thread(mask,m.brass,[[s*.349,-.039,.384],[s*.486,.062,.044],[s*.511,.124,-.213]],.027);
  }
  thread(h,m.gold,[[-.141,-.068,.884],[0,.018,.924],[.141,-.068,.884]],.034);
  tuft(h,m.gold,[[0,-.193,.789,.113],[0,-.271,.913,.123],[0,-.474,.891,.008]],12);
  for(let i=-2;i<=2;i++){
    const f=feather(h,i%2?m.amber:m.cream,i*.156,.849-.023*Math.abs(i),.36,.35,i*.294,.064);
    f.rotation.x=-.873;
  }
}
function gown(body,m){
  shell(body,m.purple,[[-.639,.713,.561],[-.497,.696,.571],[.154,.727,.571],
    [.557,.697,.55],[.826,.472,.317]],32);
  rim(body,m.gold,-.611,.712,.569,.037);
  rim(body,m.blue,-.533,.711,.569,.036);
  for(const s of both){
    for(let i=0;i<4;i++){
      const a=s*(.224+.332*i);
      const tile=group(body,.712*sin(a),-.351,.566*cos(a),0);
      tile.rotation.y=a;
      star(tile,m.brass,0,0,.012,.057);
    }
    const fold=group(body,s*.168,.297,.531);
    fold.rotation.z=-s*.469;
    block(fold,m.blue,0,0,0,.233,.924,.061,.024);
    for(const k of both)block(fold,m.gold,k*.109,0,.023,.026,.886,.041);
  }
  for(let i=0;i<4;i++)for(let j=-1;j<=1;j++)
    feather(body,i%2?m.cream:m.amber,j*.099,.647-i*.106,.555,.209,j*.219,.072);
  thread(body,m.gold,[[-.551,.558,.373],[-.311,.231,.606],[0,.083,.694],[.311,.231,.606],[.551,.558,.373]],.025,26);
  ball(body,m.gold,0,.069,.717,.138,.153,.041);
  star(body,m.teal,0,.064,.762,.114);
  ball(body,m.glow,0,.069,.776,.057,.068,.027);
}
function wing(body,m,d){
  const arm=bone(body,'arm'+d,d*.615,.456,-.032);
  const fore=bone(arm,'fore'+d,0,-.635,0),hand=bone(fore,'hand'+d,0,-.562,0);
  ball(arm,m.rust,0,-.289,0,.279,.518,.323);
  for(let i=-1;i<=1;i++){
    const f=feather(arm,m.amber,i*.127,-.039,.214,.425,.236*i,.114);
    f.rotation.x=-.038;
  }
  for(let i=-2;i<=2;i++){
    const f=feather(fore,i%2?m.umber:m.rust,i*.098,.174,.025-.036*Math.abs(i),.936-Math.abs(i)*.072,i*.197,.159);
    ball(f,m.amber,0,-.582,.086,.057,.111,.02,10);
  }
  if(d>0){
    const glass=bone(hand,'glass',0,-.069,.151);
    bar(glass,m.glove,[0,-.449,0],[0,.426,0],.083,.092);
    for(let i=0;i<6;i++)rim(glass,i%2?m.leather:m.brass,-.321+i*.072,.087,.087,.016,0,0,16);
    bar(glass,m.brass,[0,.184,0],[0,.396,0],.093,.176);
    circle(glass,m.dark,0,.916,0,.593,.104);
    circle(glass,m.gold,0,.916,.079,.588,.072);
    circle(glass,m.glow,0,.916,.125,.499,.018);
    thread(glass,m.eye,[[-.392,.963,.136],[-.337,1.118,.136],[-.217,1.239,.136]],.031);
    ball(glass,m.eye,-.111,1.285,.132,.034);
  }else{
    const tome=bone(hand,'book',0,-.062,.162);
    for(const s of both){
      const cover=group(tome,.251*s,0,0);cover.rotation.y=s*.226;
      block(cover,m.wine,0,0,0,.536,.689,.084,.033);
      block(cover,m.linen,0,0,.068,.471,.603,.073,.021);
      for(let line=0;line<5;line++)block(cover,m.umber,0,.196-.088*line,.111,.336-.049*(line%2),.021,.009);
    }
    block(tome,m.red,0,-.216,.154,.055,.389,.022);
  }
}
function create(base){
  const m={...base,cream:dye(base.linen,0xffefc1),rust:dye(base.red,0xc66637),
    umber:dye(base.glove,0x532630),amber:dye(base.linen,0xffb43b),purple:dye(base.blue,0x653999)};
  const root=group(),body=bone(root,'body',0,1.173,0),head=bone(body,'head',0,1.356,.061);
  gown(body,m);face(head,m);
  for(const s of both){
    const foot=bone(root,'foot'+s,s*.341,.113,.018);
    bar(foot,m.amber,[0,0,0],[0,.587,0],.091,.121);
    for(let n=-1;n<=1;n++){
      tuft(foot,m.gold,[[0,0,0,.082],[n*.107,.019,.211,.072],[n*.16,-.023,.365,.036]],8);
      bar(foot,m.umber,[n*.16,-.024,.361],[n*.197,-.093,.447],.043,.004);
    }
    wing(body,m,s);
  }
  return {root,object:weld(root)};
}
function pose(b,state,m){
  const {t,sway,breath,action:a,follow:f,direction:d,tap}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y+=.083*breath-(sleep?.209:work?.145:0);
  b.body.rotation.set(sleep?.531:work?.211+.102*f:wait?-.083:-.07,work?.311*d*f:.113*sway,wait?-.171:.065*sway);
  b.head.rotation.set(sleep?.458:work?.185+.184*a:wait?-.239+.064*tap:-.037,
    work?.327*d*a:wait?.593*d*a:sleep?.079:.817*d*a,
    sleep?.371:work?-.237+.116*f:wait?.146:.194*d*f);
  for(const s of both){
    b['eye'+s].scale.y=sleep?.051:1-.931*Math.max(0,cos(1.547*t+1.64))**92;
    b['pupil'+s].position.x=.063*d*a;
    b['brow'+s].rotation.z=s*(work?.233:wait?.337:.114*sway);
    b['tuft'+s].rotation.z=s*(sleep?-.642:wait?.126*tap:.101*breath);
    if(wait&&s===1)b.foot1.rotation.x=-.514*tap;
  }
  if(!work)b.book.scale.setScalar(.0001);
  if(work){
    grasp(b.arm1,b.fore1,b.hand1,V(.648+.249*d*a,.129+.163*f,1.041),V(1,-.294,.147),.046,.041,.143*d*a);
    grasp(b['arm-1'],b['fore-1'],b['hand-1'],V(-.242,.081,1.035),V(-1,-.177,.202),0,0,0);
    b.book.rotation.x=-.735-.216*f;
  }else if(wait){
    signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.494);
    b['fore-1'].scale.y=1.284;
    b['arm-1'].rotation.z+=.125;
    b['fore-1'].rotation.z+=.248;
    b.glass.scale.setScalar(.0001);
    b.arm1.rotation.z=.207+.144*tap;
  }else if(sleep){
    b.glass.scale.setScalar(.0001);
    for(const s of both){
      b['arm'+s].rotation.x=-1.284;
      b['arm'+s].rotation.y=-s*.678;
      b['fore'+s].rotation.z=-s*.736;
    }
  }else{
    b.arm1.rotation.z=.647+.107*breath;
    b.glass.rotation.z=-.936+.135*sway;
    b['arm-1'].rotation.z=-.187-.196*f;
  }
}
export const reviewer={height:3.733,create,pose};
