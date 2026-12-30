import {V,PI,sin,cos,both,group,bone,ball,bar,tuft,rim,star,dye,weld} from './forge.js';
import {grasp,signal} from './joints.js';

function create(base){
  const m={...base,skin:dye(base.glove,0xb33ae2),spot:dye(base.glove,0xff88bb),
    velvet:dye(base.blue,0x4d196d),cap:dye(base.red,0xdb2762),lemon:dye(base.glove,0xffbc11)};
  const root=group(),body=bone(root,'body',0,1.12,0);
  const head=bone(body,'head',0,.795,.019);
  ball(body,m.skin,0,-.045,0,.784,.564,.695,24);
  ball(head,m.skin,0,.103,-.09,.956,1.032,.864,32);
  ball(head,m.skin,0,-.236,.128,.964,.646,.828,26);
  for(const s of both){
    const eye=bone(head,'eye'+s,s*.384,-.09,.795);
    ball(eye,m.velvet,0,.014,-.032,.348,.397,.195,20);
    ball(eye,m.linen,0,0,0,.321,.361,.206,22);
    const pupil=bone(eye,'pupil'+s,-s*.041,0,.164);
    ball(pupil,m.black,0,0,0,.203,.259,.096,18);
    ball(pupil,m.eye,-.067,.105,.087,.058,.067,.022,10);
    ball(pupil,m.linen,.09,-.083,.083,.029,.029,.016,8);
    const brow=bone(head,'brow'+s,s*.413,.292,.708);
    tuft(brow,m.velvet,[[-s*.225,0,.087,.03],[0,.054,0,.061],[s*.247,-.019,-.144,.003]]);
    ball(head,m.spot,s*.549,-.408,.771,.116,.057,.042,12);
    for(let i=0;i<3;i++)ball(head,m.spot,s*(.799-.034*i),-.204+.124*i,.571,.049-.008*i,.047-.008*i,.037,8);
  }
  const pout=bone(head,'pout',0,-.463,.919);
  ball(pout,m.wine,0,0,.02,.108,.099,.04);
  const lip=group(pout,0,0,.048);lip.rotation.x=PI/2;
  rim(lip,m.spot,0,.115,.099,.044,0,0,20);
  const hat=bone(head,'hat',-.041,.798,-.112);
  ball(hat,m.velvet,0,.025,0,.81,.185,.751,24);
  rim(hat,m.gold,-.027,.798,.741,.02);
  ball(hat,m.cap,-.146,.198,0,.967,.341,.85,28);
  tuft(hat,m.velvet,[[-.18,.482,0,.076],[-.215,.613,0,.057],[-.288,.64,0,.019]]);
  for(const [x,y,z,r,c] of [[.24,.278,.766,.113,m.glow],[.405,.202,.692,.064,m.lemon],[.153,.171,.811,.045,m.linen]]){
    ball(hat,c,x,y,z,r,r,.045,12);
  }
  star(hat,m.gold,-.504,.154,.803,.138);
  rim(body,m.velvet,-.116,.79,.698,.056);
  rim(body,m.gold,-.167,.792,.702,.017);
  for(const s of both){
    for(let i=0;i<2;i++){
      const leg=bone(root,'leg'+s+i,s*.25,.927,i?.21:-.24);
      leg.rotation.y=s*(i?-.486:.849);
      tuft(leg,m.skin,[[0,0,0,.321],[s*.326,-.39,.038,.28],[s*.683,-.705,.092,.209],
        [s*1.041,-.738,.102,.156],[s*1.224,-.579,.13,.106],[s*1.148,-.469,.16,.016]],20,14);
      for(let j=0;j<4;j++)ball(leg,m.spot,s*(.536+.167*j),-.738-.081*sin(.916*j),.257,.069,.063,.041,8);
    }
    const curl=bone(body,'curl'+s,s*.546,-.155,-.225);
    tuft(curl,m.skin,[[0,0,0,.26],[s*.433,-.251,0,.222],[s*.925,-.21,-.14,.164],
      [s*1.165,.15,-.157,.119],[s*1.005,.303,-.184,.074],[s*.951,.171,-.146,.011]],20,12);
    for(let j=0;j<4;j++)ball(curl,m.spot,s*(.58+.154*j),-.275+.04*j*j,.141-.045*j,.077-.007*j,.064,.044,8);
    const arm=bone(body,'arm'+s,s*.559,.015,.315);
    const fore=bone(arm,'fore'+s,0,-.701,0),hand=bone(fore,'hand'+s,0,-.724,0);
    for(const [joint,r,q,h] of [[arm,.252,.192,.701],[fore,.192,.136,.724]]){
      ball(joint,m.skin,0,0,0,r,r,r,14);
      bar(joint,m.skin,[0,0,0],[0,-h,0],r,q,16);
      for(let i=0;i<3;i++)ball(joint,m.spot,0,-.105-.216*i,r-.016*i,.072,.081,.026,10);
    }
    rim(fore,m.gold,-.598,.153,.153,.036,0,0,16);
    tuft(hand,m.skin,[[0,.053,0,.151],[s*.136,-.16,0,.152],[s*.039,-.368,.026,.121],
      [-s*.172,-.368,.048,.101],[-s*.209,-.228,.086,.064],[-s*.089,-.203,.087,.006]],16,12);
    if(s===1){
      const palette=bone(hand,'palette',0,-.222,.113);
      ball(palette,m.leather,0,0,0,.647,.473,.074,24);
      ball(palette,m.linen,0,.008,.034,.619,.452,.059,24);
      ball(palette,m.velvet,.274,-.126,.096,.105,.094,.012);
      for(const [i,c] of [m.cap,m.scarlet,m.lemon,m.glow,m.blue,m.skin].entries()){
        const a=.662*i+.11;
        ball(palette,c,.458*cos(a),.318*sin(a),.092,.1,.085,.05,12);
        ball(palette,c,.424*cos(a+.134),.254*sin(a+.136),.109,.041,.065,.024,8);
      }
    }else{
      const brush=bone(hand,'brush',0,-.24,.054);
      bar(brush,m.wood,[0,-.705,0],[0,.666,0],.048,.107,16);
      bar(brush,m.brass,[0,.61,0],[0,.916,0],.118,.147,16);
      for(const y of [.615,.671,.885])rim(brush,m.gold,y,.127+(y-.61)*.087,.127+(y-.61)*.087,.018,0,0,16);
      tuft(brush,m.linen,[[0,.899,0,.141],[0,1.04,0,.176],[.037,1.194,0,.131],[.079,1.28,0,.061]]);
      tuft(brush,m.glow,[[0,1.05,0,.181],[.047,1.204,0,.131],[.123,1.321,0,.066],[.107,1.433,.015,.004]]);
      ball(brush,m.glow,-.105,1.026,.088,.045,.118,.05,10);
    }
  }
  return {root,object:weld(root)};
}

function pose(b,state,m){
  const {t,breath,sway,action:a,follow:f,tap,direction:d}=m;
  const work=state==='working',wait=state==='waiting',sleep=state==='asleep';
  b.body.position.y+=.061*breath-(sleep?.455:work?.087:0);
  b.body.rotation.set(sleep?.344:work?.114+.069*f:wait?-.098:0,work?.174*d*f:.115*sway,wait?-.135:.056*sway);
  b.head.rotation.set(sleep?.34:work?.139+.076*a:wait?-.264:0,
    sleep?.252:work?-.351+.301*a:wait?.322*d*a:.659*d*f,sleep?.374:work?.227:wait?.126:-.123+.172*sway);
  b.hat.rotation.z=.216+.063*breath;
  b.pout.scale.y=wait?1.224+.249*tap:sleep?.408:1;
  for(const s of both){
    b['eye'+s].scale.y=sleep?.054:1-.936*Math.max(0,cos(1.656*t+1.413))**95;
    b['pupil'+s].position.x+=work?-.073+.108*a:.051*d*a;
    b['brow'+s].rotation.z=s*(work?.281:wait?.32+.152*tap:sleep?-.265:.154*sway);
    b['curl'+s].rotation.z=s*(sleep?-.052:wait?.372*tap:work?.311*a:-.211+.298*breath);
    for(let i=0;i<2;i++){
      const leg=b['leg'+s+i];
      leg.scale.y=sleep?.454:1;
      leg.position.y*=leg.scale.y;
      leg.rotation.y+=.085*sin(t+s+i);
      if(wait&&s===1&&i)leg.rotation.z=.224*tap;
    }
  }
  if(work){
    grasp(b['arm-1'],b['fore-1'],b['hand-1'],V(-.892+.518*a,.153+.193*f,1.296),V(-1,-.25,.152),0,0,0);
    grasp(b.arm1,b.fore1,b.hand1,V(.794,.071,1.007),V(1,-.311,.054),0,0,0);
    b.brush.rotation.set(-.119+.348*f,0,.624-.528*a);
    b.palette.rotation.set(-.57,-.256,.194);
  }else{
    if(wait){
      signal(b['arm-1'],b['fore-1'],b['hand-1'],m,1.408);
      b['fore-1'].scale.y=1.361;
      b['arm-1'].rotation.z+=.157;
    }
    for(const s of both){
      if(wait&&s<0)continue;
      const target=sleep?V(.316*s,.084,.887):V(1.081*s,-.196+.097*breath,.822);
      grasp(b['arm'+s],b['fore'+s],b['hand'+s],target,V(s,-.162,.101),0,0,sleep?-s*1.264:0);
    }
    b.brush.rotation.z=.719;
    b.brush.scale.setScalar(wait||sleep?.0001:.812);
    b.palette.rotation.set(-.173,-.328,-.436);
    b.palette.scale.setScalar(wait||sleep?.0001:.814);
  }
}
export const designer={height:3.777,create,pose};
