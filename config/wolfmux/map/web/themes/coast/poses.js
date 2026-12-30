import { restPainter } from './acting.js';
import { pulse } from './rhythm.js';

export function stationOffset({ activity, job }){
  if(activity==='waiting')return -1.19;
  if(activity==='quiet')return job==='checker'?1.10:-.92;
  if(activity==='unknown')return -.78;
  if(activity==='working')return job==='checker'?1.02:job==='reader'?.39:.16;
  return 0;
}

export function figureStance(root,j,job,activity,stationHeading){
  const working=activity==='working',waiting=activity==='waiting',asleep=activity==='asleep';
  const painter=job==='designer',drone=job==='checker';
  const landed=asleep&&drone,parked=activity==='quiet'&&drone;
  const arms=[j['arm-1'],j.arm1].filter(Boolean);
  const side=stationHeading<0?-1:1;
  // The raised right arm reads on the same side of the screen for every cast.
  const signalArm=painter?j['arm-1,1']:j['arm-1'];
  const signalTip=j['wrist-1'];

  function settleArms(){
    if(painter){
      restPainter(j,asleep);
    } else if(!drone) {
      for(const arm of arms){
        arm.rotation.x+=.26;
        arm.rotation.z-=Math.sign(arm.position.x)*.22;
      }
    }
    if(job==='builder'&&!asleep)j.wrist1.rotation.x+=1.262;
  }

  function invite(progress){
    const raise=pulse(progress,.04,.22,.77);
    const curl=pulse(progress,.23,.37,.47)+.79*pulse(progress,.47,.58,.72);
    j.head.rotation.x-=.12*raise;
    j.body.rotation.x+=.11*raise;
    if(j.hips){
      j.hips.position.x-=.095*raise;
      j.body.position.x+=.061*raise;
    }
    if(painter){
      signalArm.position.y+=.37;
      signalArm.position.x-=.19;
      signalArm.scale.multiplyScalar(1.39);
      signalArm.rotation.z=-.21-.14*curl;
      signalArm.rotation.y=-.11+.09*raise;
    } else if(drone){
      signalArm.rotation.z-=.54+.39*raise;
      j.head.rotation.z+=.17*curl;
    } else if(signalArm){
      signalArm.position.y+=.17;
      signalArm.scale.multiplyScalar(1.10);
      signalArm.rotation.x-=2.83+.18*raise;
      signalArm.rotation.z+=.37+.21*curl;
      if(signalTip)signalTip.rotation.x-=.32*curl;
      else signalArm.rotation.x-=.12*curl;
    } else {
      j.head.position.y+=.18+.16*raise;
      j.lamp.rotation.z-=.87+.52*raise-.32*curl;
      j['eye-1'].rotation.z-=.41*curl;
    }
  }

  return {
    landed,parked,
    apply() {
      if(working){
        root.rotation.y=stationHeading*.8;
        j.body.rotation.x+=.19;
        j.head.rotation.x+=.19;
        j.head.rotation.y+=stationHeading*.13;
        if(drone){
          j.body.rotation.x+=.41;
          j.arm1.rotation.z+=.46;
          j['arm-1'].rotation.z-=.46;
          j.tool.position.y-=.1;
        } else {
          for(const arm of arms)arm.rotation.x-=.17;
        }
      } else if(landed){
        j.body.position.y-=.873;
        j.body.rotation.z+=.19;
        j.body.rotation.x+=.12;
        j.head.rotation.x+=.22;
        j.tool.position.y+=.42;
      } else if(parked){
        root.rotation.y=stationHeading*.22;
        j.body.rotation.z+=.055;
        j.head.rotation.x+=.23;
        j.tool.position.y+=.32;
      } else if(asleep){
        root.scale.y*=.767;
        j.body.rotation.x+=.202;
        j.head.rotation.x+=.357;
        j.head.rotation.z+=.168;
        if(painter)settleArms();
      } else if(activity!=='stopped'){
        settleArms();
        if(waiting){
          root.rotation.y=-side*.24;
          j.body.rotation.x-=.24;
          j.head.rotation.x-=.35;
        } else {
          root.rotation.y=stationHeading*.36;
          j.body.rotation.x-=.095;
          j.head.rotation.x+=.126;
          if(painter){
            j.face.scale.y*=.49;
            j.face.position.y-=.027;
          }
        }
      }
    },
    invite,
  };
}
