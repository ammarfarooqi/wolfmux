// Relay artwork. All inline icons are decorative.
const svg=(w,h,body,cls='')=>`<svg class="${cls}" viewBox="0 0 ${w} ${h}" aria-hidden="true" xmlns="http://www.w3.org/2000/svg">${body}</svg>`
export const wolf = `<path d="M41 43L67 19L69 3L87 16L102 1L104 29L126 38L118 51L100 54L91 72L82 62L57 79L61 62L26 67L44 54H12L24 43Z" fill="currentColor"/>
<path d="M83 36L98 40L90 44Z" fill="#ffdd59"/>
<path d="M51 26H14L20 19H59ZM36 39H1L7 32H44ZM118 39L123 41L117 46Z" fill="currentColor"/>`
const colors=['#f74722','#ffda51','#b69cff','#15322c']
// Extend only the horizontal runs beyond the viewBox on wide displays.
// A one-unit overlap with each end of the path avoids a fractional-pixel seam.
export const ribbons = svg(1440, 650, colors.map((color, i) => {
  const offset = i * 24;
  const left = 105 + offset;
  const right = 85 + offset;
  return `<g fill="none" stroke="${color}" stroke-width="25">
    <line x1="-100vw" x2="-7" y1="${left}" y2="${left}"/>
    <path d="M-8 ${left}H56 Q${158-offset} ${left} ${158-offset} 207V415
      Q${158-offset} ${505+offset} 265 ${505+offset}H1160
      Q${1280+offset} ${505+offset} ${1280+offset} 390V228
      Q${1280+offset} ${right} 1416 ${right}H1455"/>
    <line transform="translate(1454 0)" x2="100vw" y1="${right}" y2="${right}"/>
  </g>`;
}).join(''), 'ribbons');
export const stamp=svg(154,154,`<path fill="#ffda51" d="${Array.from({length:36},(_,i)=>{
  const a=i*Math.PI/18,r=i%2?65:76
  return (i?'L':'M')+(77+Math.cos(a)*r)+' '+(77+Math.sin(a)*r)
}).join('')}Z"/><g transform="translate(18 45) scale(.88)">${wolf}</g>`,'speed')
export const down=svg(60,60,'<path d="M30 3V54M6 30L30 54L54 30" fill="none" stroke="currentColor" stroke-width="7"/>','down')
export const route=svg(490,280,`
<g stroke="currentColor" stroke-width="16" fill="none"><path d="M0 65H340a74 74 0 1 1 0 148H120"/><path d="M162 167L116 213L162 259"/></g>
<g fill="#ffda51" stroke="currentColor" stroke-width="8"><circle class="stop" cx="120" cy="65" r="42"/><circle class="stop" cx="302" cy="65" r="42" fill="#f6f3e9"/><circle class="stop" cx="302" cy="213" r="42" fill="#b69cff"/></g>
<g fill="none" stroke="currentColor" stroke-width="5" stroke-linejoin="round"><path d="M100 55L120 46L140 55V76L120 86L100 76ZM100 55L120 64L140 55M120 64V86"/><path d="M280 49H324V80H280ZM280 49L302 67L324 49"/><path d="M283 213L297 227L321 199"/></g>`,'loop')
