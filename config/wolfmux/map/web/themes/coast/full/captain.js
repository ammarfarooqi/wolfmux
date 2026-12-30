import {grasp,signal} from './joints.js';
import {V,PI,sin,cos,both,group,bone,ball,block,bar,thread,plate,shell,rim,star,tuft,dye,blend,weld} from './forge.js';

function earsAndFace(head,m){
  ball(head,m.fur,0,0,-.075,.707,.716,.698,30);
  for(const d of both){
    const ear=bone(head,'ear'+d,d*.49,.356,-.126);
    ear.rotation.z=-d*.348;
    tuft(ear,m.fur,[[0,0,-.041,.291],[d*.025,.289,-.064,.244],
      [d*.104,.68,-.103,.163],[d*.131,.956,-.047,.041],[d*.131,.989,-.029,.003]],16,14);
    tuft(ear,m.black,[[0,.112,.129,.143],[d*.037,.331,.089,.113],[d*.127,.731,-.012,.003]]);
    tuft(ear,m.rose,[[0,.137,.168,.117],[d*.046,.354,.117,.112],[d*.124,.677,.014,.003]]);
    for(let i=0;i<3;i++)tuft(ear,m.cream,[[d*(i*.064-.122),.158,.205,.062],[d*.036,.283,.241,.052],
      [d*(.065+i*.066),.342+i*.047,.198,.002]],7,6);
    for(let i=0;i<4;i++){
      const y=.033-.125*i;
      tuft(head,i===0?m.fur:m.cream,[[d*.44,y,.139,.232],[d*.675,y-.126,.146,.133],
        [d*(.889-i*.064),y-.052-.019*i,.036,.005]],9,8);
    }
    const cheek=group(head,d*.372,-.225,.329);
    cheek.rotation.y=d*.349;
    ball(cheek,m.cream,0,0,0,.352,.293,.204,20);
    const eye=bone(head,'eye'+d,d*.265,.032,.536);
    eye.rotation.y=d*.21;
    ball(eye,m.black,0,0,0,.173,.192,.065,20);
    ball(eye,m.cream,0,-.007,.041,.153,.159,.049,22);
    const pupil=bone(eye,'pupil'+d,-d*.025,-.007,.084);
    ball(pupil,m.amber,0,0,0,.111,.144,.037,20);
    ball(pupil,m.black,-.009,.012,.027,.078,.107,.034,20);
    ball(pupil,m.eye,-.041,.062,.061,.029,.029,.018,10);
    ball(pupil,m.eye,.018,-.032,.059,.011,.011,.011,8);
    const brow=bone(head,'brow'+d,d*.267,.166,.582);
    brow.rotation.y=d*.233;
    tuft(brow,m.cream,[[-d*.184,-.01,.014,.029],[0,.042,.023,.069],[d*.224,.017,-.05,.005]],10);
  }
  // A raised snout, two lips and a lower jaw let the mouth open on orders.
  ball(head,m.fur,0,-.131,.528,.252,.247,.307,20);
  const jaw=bone(head,'jaw',0,-.367,.435);
  ball(jaw,m.cream,0,-.038,.213,.284,.146,.221,22);
  ball(jaw,m.black,0,.072,.258,.28,.086,.226,20);
  ball(jaw,m.rose,0,.055,.406,.111,.044,.079);
  for(const d of both){
    ball(head,m.cream,d*.142,-.242,.688,.236,.18,.238,18);
    for(let i=0;i<3;i++)ball(head,m.fur,d*(.174+.058*i),-.244+.047*(i%2),.923-.02*i,.016,.017,.009,8);
  }
  ball(head,m.black,0,-.125,.916,.18,.127,.117,20);
  ball(head,m.fur,-.037,-.064,1.006,.048,.019,.012,10);
  const cap=bone(head,'cap',0,.489,.029);
  cap.rotation.z=-.119;
  shell(cap,m.navy,[[-.076,.68,.661],[.113,.747,.722],[.244,.799,.804],[.311,.706,.665],[.328,.01,.01]],38);
  rim(cap,m.gold,.235,.797,.801,.023);
  const compass=group(cap,0,.329,0);
  compass.rotation.x=-PI/2;
  star(compass,m.teal,0,0,0,.372);
  star(compass,m.gold,0,0,.014,.265);
  ball(compass,m.brass,0,0,.026,.057,.057,.023);
  rim(cap,m.teal,.031,.718,.709,.039);
  const peak=group(cap,0,-.052,.43);
  peak.rotation.x=.102;
  ball(peak,m.dark,0,0,0,.646,.051,.541,26);
  thread(peak,m.gold,[[-.562,.009,.246],[-.293,.02,.467],[0,.023,.531],[.293,.02,.467],[.562,.009,.246]],.017,26);
  const crest=group(cap,0,.139,.767);
  ball(crest,m.brass,0,0,0,.139,.139,.031);
  ball(crest,m.teal,0,0,.024,.117,.117,.024);
  star(crest,m.gold,0,0,.054,.147);
  for(const d of both)for(let i=0;i<3;i++){
    const leaf=ball(crest,m.gold,d*(.185+i*.061),.001+i*.018,-.024-i*.016,.071,.026,.018,10);
    leaf.rotation.z=d*(.733-.145*i);
  }
}

function coat(t,m){
  shell(t,m.navy,[[-.853,.644,.45],[-.711,.626,.454],[-.344,.508,.372],[.079,.519,.381],
    [.389,.652,.46],[.594,.62,.381],[.751,.329,.306]],36);
  rim(t,m.gold,-.826,.639,.454,.021);
  rim(t,m.teal,-.768,.637,.451,.028);
  for(const d of both){
    const lapel=group(t,d*.224,.417,.416);
    lapel.rotation.y=d*.245;
    plate(lapel,m.teal,0,[[-d*.178,-.267],[d*.281,.15],[d*.133,.163],[d*.131,.281],[-d*.115,.211]],.022,.007);
    thread(lapel,m.gold,[[-d*.178,-.273,.037],[d*.297,.159,.029],[d*.145,.17,.03]],.014);
    for(let i=0;i<4;i++){
      const y=.241-i*.139,z=.406-.016*i;
      ball(t,m.gold,d*.172,y,z,.046,.046,.026,10);
      if(i<3)thread(t,m.brass,[[d*.175,y,z],[d*.31,y-.052,z-.051],[d*.437,y+.074,z-.155]],.012);
    }
    const pocket=group(t,d*.356,-.504,.307);
    pocket.rotation.y=d*.431;
    block(pocket,m.teal,0,0,0,.239,.142,.053,.026);
    ball(pocket,m.brass,0,0,.029,.028,.027,.013);
  }
  shell(t,m.leather,[[-.396,.547,.41],[-.207,.541,.408]],32);
  block(t,m.gold,0,-.299,.411,.261,.196,.054,.021);
  block(t,m.glove,0,-.298,.443,.184,.128,.041);
  star(t,m.gold,0,-.294,.467,.069);
  for(let i=0;i<3;i++){
    const scarf=rim(t,i===0?m.wine:m.red,.639+.072*i,.438,.391,.082);
    scarf.rotation.z=.12*(i-1);
  }
  const tie=bone(t,'tie',-.266,.724,-.21);
  tuft(tie,m.red,[[0,0,0,.114],[-.389,-.06,-.141,.111],[-.856,-.418,-.311,.079],[-1.157,-.353,-.434,.005]],13);
}

function arm(t,m,d){
  const a=bone(t,'arm'+d,d*.581,.513,0);
  const fore=bone(a,'fore'+d,0,-.552,0),hand=bone(fore,'hand'+d,0,-.507,0);
  ball(a,m.navy,0,-.184,0,.231,.371,.241);
  ball(a,m.gold,0,.046,0,.253,.108,.304);
  for(let i=-2;i<=2;i++){
    const x=d*(.229-.024*Math.abs(i)),z=i*.091;
    bar(a,m.brass,[x,.046,z],[x,-.106,z],.028);
  }
  shell(fore,m.navy,[[-.521,.176,.193],[-.358,.207,.219],[-.069,.189,.193],[.105,.138,.142]],22);
  for(let i=0;i<3;i++)rim(fore,i===2?m.teal:m.gold,-.434+i*.069,.197,.212,.017,0,0,18);
  ball(hand,m.leather,0,-.129,.026,.171,.207,.167);
  ball(fore,m.glove,0,-.504,0,.174,.058,.186);
  for(let i=0;i<4;i++)ball(hand,m.glove,d*.047,-.054-i*.062,.129,.141,.043,.083,10);
  ball(hand,m.leather,-d*.142,-.113,.121,.073,.107,.085);
  if(d===1){
    const scope=bone(hand,'scope',0,-.096,.131);
    for(const [metal,z,r,length] of [[m.brass,-.26,.117,.277],[m.gold,-.028,.143,.178],
      [m.dark,.126,.147,.517],[m.gold,.526,.174,.182],[m.black,.686,.141,.04]]){
      bar(scope,metal,[0,0,z],[0,0,z+length],r,r,24);
    }
    bar(scope,m.glove,[0,-.311,0],[0,0,0],.042);
    ball(scope,m.glow,0,0,.728,.118,.118,.026);
    for(let i=0;i<5;i++)bar(scope,m.brass,[0,0,.161+.041*i],[0,0,.18+.041*i],.15,.15,18);
  }else{
    const roll=bone(hand,'roll',0,-.14,.092);
    bar(roll,m.linen,[-.515,0,0],[.507,0,0],.092,.092,16);
    for(const side of both)bar(roll,m.red,[side*.226,0,0],[side*.276,0,0],.101,.101);
    ball(roll,m.gold,-.234,0,.094,.061,.064,.031);
  }
}

function create(base){
  const m={...base,fur:dye(base.blue,0x5f7796),cream:dye(base.linen,0xffefcf),
    rose:dye(base.red,0xeb8070),amber:dye(base.teal,0xffa233),navy:dye(base.blue,0x173772)};
  const root=group(),hips=bone(root,'hips',0,1.229,0);
  const torso=bone(hips,'torso',0,.424,0),head=bone(torso,'head',0,1.251,0);
  for(const d of both){
    const thigh=bone(hips,'leg'+d,d*.27,0,0);
    const boot=bone(thigh,'boot'+d,0,-.577,0);
    bar(thigh,m.navy,[0,0,0],[0,-.61,0],.213,.179);
    shell(boot,m.glove,[[-.526,.188,.216],[-.304,.163,.167],[-.021,.22,.221],[.065,.229,.217]],22);
    rim(boot,m.leather,.025,.227,.224,.047);
    rim(boot,m.gold,-.345,.182,.189,.024);
    ball(boot,m.leather,0,-.452,.131,.223,.164,.326);
    block(boot,m.dark,0,-.567,.118,.469,.139,.694,.064);
    arm(torso,m,d);
  }
  const tail=bone(hips,'tail',0,-.147,-.262),end=bone(tail,'tailTip',-.794,-.402,-.291);
  const brush=tuft(tail,m.fur,[[0,0,0,.124],[-.514,-.311,-.29,.204],[-1.095,-.315,-.354,.298],[-1.348,-.054,-.29,.211]],24,13);
  blend(brush,end,(_,v)=>v*v);
  tuft(end,m.cream,[[-.32,.109,-.063,.292],[-.63,.443,.004,.197],[-.799,.789,.067,.006]],14,12);
  coat(torso,m);earsAndFace(head,m);
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,direction:d,choice,tap}=m;
  const scan=state==='working',wait=state==='waiting',rest=state==='asleep';
  const glance=scan?.474*d*a:wait?.788*d*a:rest?0:.617*d*a;
  const y=rest?.784:1.224;
  b.hips.position.set(rest?0:.068*sway,y,.021);
  b.hips.rotation.y=-.185+.061*sway;
  b.torso.rotation.set(rest?.421+.071*breath:wait?-.196:scan?.174+.103*f:-.067,
    .246+(scan?.334:wait?.197:.277)*d*f,wait?-.148*d*f:.071*sway);
  b.torso.scale.y+=.045*breath;
  b.head.rotation.set(rest?.412+.087*breath:wait?-.221+.174*tap:scan?.043-.067*a:.105*sway,
    -.098+glance,rest?.369:wait?.207:scan?-.069:.192*d*f);
  b.cap.rotation.x+=rest?.327:.039*breath;
  b.jaw.rotation.x=scan?.504*tap:rest?.137+.063*breath:.047;
  b.tie.rotation.y=.244*sway+.338*f;
  b.tail.rotation.z=rest?-.046:wait?-1.223-.131*tap:scan?-.327-.217*f:.246+.112*sway;
  b.tail.rotation.y=rest?-.584:wait?.41*sin(t*4.387):.231*sin(t*1.893);
  b.tailTip.rotation.z=rest?-.14+.081*breath:-.106+.16*sin(t*2.109-.615);
  for(const s of both){
    b['leg'+s].rotation.set(rest?-1.313:wait&&s===1?-.35*tap:0,0,s*(rest?.451:.186)-.071*sway);
    b['boot'+s].rotation.set(rest?1.301:wait&&s===1?.501*tap:0,s*.249,-s*.128);
    b['ear'+s].rotation.z+=s*(rest?-.594:wait?.268:.127*(choice===2?a:breath));
    b['brow'+s].rotation.z+=s*(rest?-.341:wait?.326:scan?.257:.113*sway);
    b['eye'+s].scale.y=rest?.104:1-.952*Math.max(0,Math.cos(1.371*t+1.38))**138;
    b['pupil'+s].position.x+=.038*d*a;
    if(rest){
      b['arm'+s].rotation.x=-.864;
      b['fore'+s].rotation.x=-.992;
      b['arm'+s].rotation.y=-s*.294;
    }
  }
  if(rest){b.scope.rotation.y=.836;return;}
  if(scan){
    // Lift the brass scope to the eye and signal with the rolled order.
    grasp(b.arm1,b.fore1,b.hand1,V(.321+.362*glance,1.241-.178*f,.775),
      V(1,-.492,.209),-.023-.271*a,glance,.157);
    b.scope.position.y=.168+.026*f;
    b['arm-1'].rotation.z=-.738-.644*a;
    b['arm-1'].rotation.x=-.867-.437*f;
    b['fore-1'].rotation.x=-.492;
    b.roll.rotation.z=.517+.439*f;
  } else if(wait){
    b.torso.rotation.y=.189;
    b.torso.rotation.z=-.063+.043*tap;
    b.head.rotation.y=.316*d*a;
    b.head.rotation.z=.151;
    signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.417);
    b['fore-1'].scale.y=1.276;
    b['arm-1'].position.x-=.086;
    b['fore-1'].rotation.z+=.258;
    b.roll.scale.setScalar(.001);
    b.arm1.rotation.z=.466;
    b.fore1.rotation.x=-.612;
    b.scope.rotation.x=1.594;
  } else {
    b.arm1.rotation.z=.19;
    b.arm1.rotation.x=-.146;
    b.fore1.rotation.x=-.471-.358*f;
    b.scope.rotation.x=1.327;
    b['arm-1'].rotation.z=-.237-.312*f;
    b['fore-1'].rotation.x=-.381-(choice===3?.582*a:0);
    b.roll.rotation.z=-.818;
    if(choice===1)b.head.rotation.x-=.452*a;
  }
}

export const captain={height:4.035,create,pose};
