import { ball, box, drum, group, hoop, rock, stick, TAU } from './forms.js';
import { gold, ice, ink, milk, navy, red, steel, sweep } from './sculpt.js';

export function station(station,state,angle,rig) {
  const {activity,job,attention}=state;
  const live=activity==='working',sleep=activity==='asleep';
  const surface=group(station,0,.793,1.181);
  const work=group(surface);
  const color=sleep?0x394558:live?0x3cffb6:activity==='waiting'?gold:0xbdc5bc;
  drum(surface,ink,-.542,.052,0,.125,.093);
  drum(surface,color,-.542,.123,0,.089,.056);
  const sign=group(station,0,0,0,-angle);
  if(attention==='blocked'||attention==='approval'){
    const marker=group(sign,.684,2.794,0);
    marker.rotation.x=-.584;
    ball(marker,ink,0,0,0,.394,.394,.095);
    ball(marker,attention==='blocked'?red:gold,0,0,.06,.346,.346,.096);
    box(marker,milk,0,.084,.17,.102,.286,.042);
    ball(marker,milk,0,-.155,.176,.063);
  }
  if(sleep){
    const moon=group(sign,-.529,2.42,.031);
    moon.rotation.x=-.547;
    sweep(moon,milk,[[.032,.297,0,.001],[-.199,.159,0,.084],[-.201,-.081,0,.121],[.017,-.236,0,.092],[.281,-.142,0,.001]]);
    rock(moon,gold,.127,.043,0,.086,.116,.042);
  } else if(attention==='review'){
    stick(surface,ink,[-.577,0,0],[-.577,.94,0],.021);
    box(surface,0x9658ee,-.416,.811,0,.312,.235,.038);
    stick(surface,milk,[-.5,.809,.025],[-.449,.764,.025],.016);
    stick(surface,milk,[-.449,.764,.025],[-.355,.861,.025],.016);
  }
  switch(job){
    case 'lead':
      drum(surface,navy,0,.053,0,.431,.096);
      hoop(surface,gold,0,.114,0,.378,.022).rotation.x=1.571;
      stick(work,gold,[0,.141,-.327],[0,.141,.327],.037);
      rock(work,red,0,.154,.287,.082,.04,.103);
      break;
    case 'builder':
      box(surface,navy,0,.096,0,.973,.182,.487,.043);
      for(const s of [-1,1])box(surface,steel,s*.197,.214,0,.359,.071,.427);
      work.position.set(.181,.327,-.078);
      if(live)for(let i=0;i<7;i++){
        const ray=group(work);ray.rotation.z=i*TAU/7;
        stick(ray,i%2?ice:gold,[0,.111,0],[0,.244+.084*(i%3),0],.038,.007);
      }
      break;
    case 'designer':
      box(surface,navy,0,.114,0,1.093,.072,.681,.031);
      box(surface,milk,0,.161,0,1.029,.039,.616);
      for(let i=0;i<5;i++)ball(work,[red,gold,0x32c89b,0x346ee9,0xb649de][i],.151*i-.334,.201,.104*Math.cos(i*3),.119,.033,.108);
      if(!live)for(const [z,dye] of [[-.223,0x32c89b],[-.303,0xb649de]]){
        stick(surface,ink,[-.38,.207,z],[.17,.207,z],.023);
        ball(surface,dye,.208,.207,z,.066,.033,.031);
      }
      break;
    case 'reader':
    case 'reviewer':
    case 'writer':
    case 'checker': {
      const frame=job==='reviewer'?work:surface;
      box(frame,0x7a3241,0,.058,0,1.009,.104,.717);
      box(frame,milk,0,.123,0,.949,.092,.667);
      for(let i=0;i<4;i++)box(frame,ink,-.181,.179,.128*i-.193,.363,.007,.031);
      if(job==='reader') {
        work.position.y=.183;
        box(work,milk,.213,0,0,.457,.014,.611);
        for(let i=0;i<4;i++)box(work,ink,.207,.012,.131*i-.197,.324,.007,.023);
      } else if(job==='checker' && live) {
        box(work,ice,0,.21,0,.044,.031,.657);
      } else if(job==='writer') {
        stick(work,gold,[0,.195,-.119],[.11,.359,-.079],.032);
      }
      break;
    }
    case 'security':
    case 'comms':
      drum(surface,navy,0,.071,0,.428,.132,.439,12);
      if(live){
        hoop(surface,ice,0,.156,0,.358,.016).rotation.x=1.571;
        stick(work,ice,[0,.164,0],[.337,.164,0],.022);
        ball(work,gold,.295,.164,0,.057);
      }
      break;
    case 'operator':
      box(surface,navy,0,.072,0,.842,.13,.472);
      for(let i=0;i<5;i++)box(surface,i%2?gold:ice,.123*i-.26,.156,.133,.083,.067,.072);
      drum(work,steel,0,.192,-.088,.137,.154,.137,6);
      box(work,ink,0,.29,-.089,.249,.047,.056);
      break;
    default:
      box(work,steel,0,.126,0,.46,.224,.357,.026);
      box(work,gold,0,.126,0,.093,.237,.364);
  }
  if(live)rig.push(work);
  return work;
}
