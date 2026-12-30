import {T,V} from './forge.js';

const down=V(0,-1,0);
// Solve a rigid chain in shoulder space. Keep the elbow toward the pole
// and preserve the absolute direction of the prop held in the hand.
export function grasp(arm,fore,hand,goal,pole,rx,ry,rz){
  const a=fore.position.length(),b=hand.position.length();
  const line=goal.sub(arm.position),d=Math.max(.082,Math.min(line.length(),a+b-.002));
  const x=(a*a+d*d-b*b)/(2*d);
  line.normalize();
  pole.addScaledVector(line,-pole.dot(line)).normalize()
    .multiplyScalar(Math.sqrt(Math.max(0,a*a-x*x))).addScaledVector(line,x);
  arm.quaternion.setFromUnitVectors(down,pole.clone().normalize());
  fore.quaternion.setFromUnitVectors(down,line.multiplyScalar(d).sub(pole).normalize());
  hand.rotation.set(rx,ry,rz);
  hand.quaternion.premultiply(fore.quaternion.clone().invert());
  fore.quaternion.premultiply(arm.quaternion.clone().invert());
}

// A vacant hand high on the viewer's left is the common waiting silhouette.
// The shoulder leads, with a second, delayed beat from the open hand.
export function signal(arm,fore,hand,m,reach=1){
  arm.position.y+=.109;
  arm.position.x-=.114;
  arm.rotation.set(-.171+.073*m.breath,.114,-2.296-.114*m.action);
  fore.rotation.set(-.096,0,-.922-.172*m.follow);
  arm.scale.y*=reach;
  hand.rotation.set(0,.217,.324*m.tap-.138*m.sway);
}
