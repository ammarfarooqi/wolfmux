import { ball, box, drum, group, hash, stick, TAU } from './forms.js';

const paper=0xfff7d6, ink=0x20374f, brass=0xffb336;
const {sin,cos,PI}=Math;
const smooth=x=>x*x*(3-2*x);

// The moving prop is attached to its actual work surface. It participates in
// the same skeleton as the character, so there is no per-frame mesh creation.
function workpiece(job,desk,side) {
  const prop=group(desk);
  switch(job) {
    case 'reader':
      prop.position.y=.176;
      box(prop,paper,.236,0,0,.471,.021,.638);
      for(let j=0;j<4;j++)box(prop,ink,.227,.013,.105*j-.181,.324,.009,.02);
      break;
    case 'reviewer':
    case 'checker':
      prop.position.set(-side*.264,.121,-.036);
      drum(prop,ink,0,.042,0,.141,.084);
      drum(prop,0xe63c39,0,.143,0,.079,.153);
      ball(prop,0xeb4646,0,.233,0,.134,.088,.133);
      break;
    case 'security':
      prop.position.set(0,.382,.554);
      box(prop,0x66ffe7,0,0,0,.635,.044,.037);
      for(const sign of [-1,1])ball(prop,paper,sign*.343,0,0,.041);
      break;
    case 'lead':
      prop.position.set(-side*.327,.213,-.259);
      stick(prop,brass,[0,0,0],[side*.119,0,.582],.032);
      ball(prop,0xf04c32,side*.119,0,.582,.063);
      break;
    case 'operator':
      prop.position.set(side*.234,.194,.011);
      box(prop,brass,0,0,0,.478,.058,.074);
      break;
    default:
      prop.removeFromParent();
      return null;
  }
  return prop;
}

// Pace and phase are deterministic per identity, independent of frame rate,
// camera and refresh order. No timeline is advanced by an independent timer.
export function animateCrew(id,state,parts,desk,rig) {
  const {body,head,tail,joints,feet,tool,side}=parts;
  const {activity,job}=state;
  const working=activity==='working';
  const asleep=activity==='asleep';
  const resting=activity==='quiet'||activity==='still'||asleep;
  const warning=['approval','blocked'].includes(state.attention||activity);
  const prop=working && workpiece(job,desk,side);
  const action=joints[side>0?1:0], other=joints[side>0?0:1];
  const wave=warning ? joints[0] : other;
  const seed=hash(id),phase=TAU*(seed%104729)/104729;
  const pace=3.31+((seed>>>11)%113)*.012;
  const start=body.position.clone(),scale=body.scale.clone(),lean=body.rotation.x;
  const face=head.rotation.clone(),wag=tail.rotation.y;
  const armA=action.rotation.clone(),armB=other.rotation.clone();
  const wrist=tool?.rotation.clone();
  rig.push(body,head,tail,...joints,...feet);
  if(tool)rig.push(tool);
  if(prop)rig.push(prop);
  const movement={
    impulse:0,
    gesture(t,kind){
      const peak=Math.sin(t*PI);
      if(peak<=movement.impulse)return;
      movement.impulse=peak;
      movement.progress=t;
      movement.kind=kind;
    },
    update(seconds,still){
      const time=seconds*pace+phase;
      body.position.copy(start);
      body.scale.copy(scale);
      body.rotation.set(lean,0,0);
      head.rotation.copy(face);
      action.rotation.copy(armA);
      other.rotation.copy(armB);
      tail.rotation.y=wag;
      if(tool)tool.rotation.copy(wrist);
      if(prop) {
        prop.rotation.set(0,0,0);
        if(job==='reviewer'||job==='checker')prop.position.y=.121;
        if(job==='security')prop.position.y=.382;
      }
      if(still)return;
      if(working) {
        const u=sin(time),v=cos(time),tap=(.5+.5*sin(2*time))**3;
        // Separate weight shift, reach and eye line. Keep the boots planted.
        body.rotation.z=.076*u;
        body.rotation.x=.042+.086*v;
        body.scale.y=1+.035*u;
        head.rotation.y+=.176*u;
        head.rotation.x+=.066*v;
        tail.rotation.y+=.263*sin(time-.654);
        other.rotation.x-=.256+.286*v;
        switch(job) {
          case 'lead':
            // Trace a course on the chart, then look back up across the table.
            prop.rotation.y=.797*u;
            other.rotation.y=-side*(.382+.441*u);
            other.rotation.x=-1.637-.177*v;
            action.rotation.x-=.245+.292*v;
            head.rotation.y-=.467*u;
            head.rotation.x+=.153*v;
            break;
          case 'builder': {
            // Quick downstroke, short impact and a slower hammer recovery.
            const down=(.5+.5*cos(time*2))**4;
            action.rotation.x=-2.223+down*.948;
            if(tool)tool.rotation.x+=down*.814-.384;
            head.rotation.x+=down*.144;
            body.scale.y-=down*.033;
            break;
          }
          case 'reviewer':
            action.rotation.x-=.261+.289*u;
            action.rotation.y+=side*.28*v;
            head.rotation.y+=.213*u;
            other.rotation.x=-2.051+.732*tap;
            prop.position.y=.121+.298*(1-tap);
            body.rotation.x+=.052*tap;
            break;
          case 'security':
            prop.position.y=.462+.216*sin(time*1.24);
            action.rotation.x-=.15+.238*u;
            action.rotation.y+=side*.379*v;
            head.rotation.y+=.339*u;
            body.rotation.y=.14*u;
            break;
          case 'designer':
            action.rotation.y-=side*(.416+.432*u);
            action.rotation.x+=.322*sin(time*2);
            if(tool)tool.rotation.z-=side*(.233+.399*v);
            head.rotation.z-=.118*u;
            head.rotation.y-=side*.136;
            break;
          case 'reader': {
            const t=time/TAU%1;
            const turn=smooth(Math.min(1,Math.max(0,(t-.334)/.557)));
            prop.rotation.z=PI*turn;
            other.rotation.y=1.168*(turn-.5);
            head.rotation.x+=.187;
            head.rotation.y+=.243*u;
            action.rotation.x-=.268*(1+v);
            break;
          }
          case 'writer':
            action.rotation.x+=.195*sin(4*time);
            action.rotation.y-=side*(.42+.417*u);
            if(tool)tool.rotation.z+=.357*cos(time*4);
            head.rotation.x+=.178;
            head.rotation.z+=.084*v;
            break;
          case 'comms':
            action.rotation.x-=.315+.414*u;
            other.rotation.x=-2.564+.431*v;
            other.rotation.z=-side*.887;
            head.rotation.z+=side*.162*v;
            head.rotation.y+=.22*u;
            break;
          case 'checker':
            prop.position.y=.121+.14*(1-tap);
            other.rotation.x=-1.931+.577*tap;
            action.rotation.x-=.193+.223*v;
            head.rotation.x+=.184*tap;
            head.rotation.z+=.123*u;
            break;
          case 'operator':
            prop.rotation.y=1.644*u;
            action.rotation.x+=.244*v;
            action.rotation.y-=side*(.318+.287*u);
            if(tool)tool.rotation.z+=.811*u;
            body.rotation.y=.157*u;
            break;
          default:
            // Plain crew do not acquire a fictional specialist tool.
            action.rotation.x=-1.335+.364*v;
            other.rotation.x=-1.335-.364*v;
            body.rotation.y=.216*u;
        }
        if(state.instrument && tool) {
          // The hand follows the current tool, even on a hammering or
          // stamping body. Keep flat objects facing out and legible.
          action.rotation.copy(armA);
          tool.rotation.copy(wrist);
          const writing=state.instrument==='pencil'||state.instrument==='writer';
          action.rotation.x+=writing?.197*sin(4*time):-.146+.168*v;
          action.rotation.y+=side*(writing?.344:.182)*u;
          tool.rotation.z+=writing?.283*cos(4*time):.115*u;
        }
        if(warning)joints[1].rotation.set(-2.45,.088*v,.67);
      } else if(resting) {
        const breath=sin(.47*time);
        body.scale.y+=.009*breath;
        head.rotation.x+=.013*breath;
      }
      if(movement.impulse){
        const {kind,progress:t,impulse:reach}=movement;
        const point=(angle)=>{wave.rotation.x+=(angle-wave.rotation.x)*reach;};
        switch(kind) {
          case 'send':
            // Wind up, then extend the free paw as the letter takes off.
            point(-2.734+.437*sin(TAU*t));
            wave.rotation.z+=.588*reach*Math.sign(wave.rotation.z);
            body.rotation.y-=side*.277*reach;
            head.rotation.x-=.364*reach;
            body.position.y+=.16*reach;
            break;
          case 'receive':
          case 'receiveReport':
            point(-2.536);
            head.rotation.x-=.381*reach;
            body.position.y+=.436*reach*reach;
            body.rotation.z+=.111*reach;
            break;
          case 'agent_rotated':
            body.rotation.y=TAU*smooth(t);
            body.position.y+=.296*reach;
            break;
          case 'task_reopened':
            head.rotation.y+=.509*sin(t*TAU*2)*reach;
            body.rotation.x-=.174*reach;
            break;
          case 'task_blocked':
            point(-2.846);
            body.rotation.x-=.151*reach;
            head.rotation.z+=.162*reach;
            break;
          case 'task_accepted':
          case 'task_unblocked':
            point(-2.832);
            body.position.y+=.422*Math.abs(sin(t*TAU))*reach;
            head.rotation.x-=.18*reach;
            break;
          case 'task_claimed':
            point(-2.622);
            head.rotation.x+=sin(t*TAU)*.274*reach;
            break;
        }
      }
    },
  };
  return movement;
}
