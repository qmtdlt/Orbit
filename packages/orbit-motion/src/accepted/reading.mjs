// All drawings share the 160 × 128 profile of Orbit's search animation.
export const duration=5
const pi=Math.PI, round=x=>Math.round(x*100)/100
function ramp(t,a,b){
  const f=Math.min(1,Math.max(0,(t-a)/(b-a)))
  return f*f*(3-2*f)
}
const beat=(t,a,b,c,d)=>ramp(t,a,b)-ramp(t,c,d)
const mix=(a,b,f)=>a+(b-a)*f

// The book, head and shoulders have separate timing. Keep both hands in book space.
function pose(t){
  const breathe=Math.sin(t*4*pi/duration)
  const first=beat(t,.04,.42,1,1.30)*.43+beat(t,.54,.94,1,1.30)*.57
  const second=beat(t,1.75,2.19,3.68,3.96)*.24+beat(t,2.28,2.71,3.68,3.96)*.26
              +beat(t,2.75,3.42,3.68,3.96)*.5
  const deep=beat(t,2.75,3.48,3.72,4.01)
  const up=beat(t,1.02,1.32,1.45,1.75)+beat(t,3.69,3.95,3.95,4.26)
  const press=beat(t,3.16,3.53,3.61,3.78)
  const lean=first*.40+second
  const hx=54+24*lean+3*press-5.8*up-.9*breathe
  const hy=35+18*lean+2.8*press-4.9*up+.75*breathe
  const sx=35+13*lean+3*press-2.8*up, sy=62+8.5*lean-2*up+.45*breathe
  const firstFlip=t<2.5
  const z=firstFlip?(t-1.09)/.75:(t-4.08)/.66
  const pick=beat(z,-.1,.24,.385,.89)
  const push=beat(z,.21,.425,.49,.88)
  const snap=beat(z,.68,.88,.89,1.12)
  const heave=beat(z,.05,.34,.38,.72)
  const dx=-4*deep+1.5*pick+.65*breathe
  const dy=1.0*breathe-6*deep+1.6*heave+1.65*snap+1.1*up
  const tilt=(-2.6*lean-3*deep+3*heave+1.6*snap+1.2*breathe)*pi/180
  const c=Math.cos(tilt),s=Math.sin(tilt)
  const B=(u,v)=>[104+dx+(u-104)*c-(v-109)*s,109+dy+(u-104)*s+(v-109)*c]
  return {hx,hy,sx,sy,lean,B,z,pick,push,snap}
}

// Upper corner and two tangents of a flexible sheet seen beyond the book cover.
// The bottom edge lags the corner as the paper springs over the binding.
const curls=[
  // phase, gutter tangent, corner tangent, top corner, edge centre, near corner, free edge controls
  [0,   109,59,100,55, 85,57,   85,57, 85,57,    82,67,81,82],
  [.15, 110,57, 97,53, 89,47,   85,52, 84,56,    82,62,79,78],
  [.34, 112,50,103,45, 98,34,   90,38, 85,45,    82,56,85,63],
  [.51, 117,48,109,42,116,26,  105,24, 94,31,    91,44,100,59],
  [.62, 114,49,121,41,130,30,  118,24,106,26,    99,39,103,48],
  [.77, 119,54,138,50,145,39,  140,35,130,34,   122,43,106,42],
  [.9,  121,57,138,51,148,46,  144,44,142,43,   133,47,118,52],
  [1,   126,55,136,52,147,49,  147,49,147,49,   140,60,133,70]
]
function curl(z){
  const f=Math.max(0,Math.min(1,z))
  const k=curls.findIndex((r,i)=>i>0 && r[0]>=f)
  const a=curls[k-1], b=curls[k], u=(f-a[0])/(b[0]-a[0])
  return a.slice(1).map((v,i)=>{
    const j=i+1, p=curls[Math.max(k-2,0)][j],n=curls[Math.min(k+1,curls.length-1)][j]
    const v1=b[j]
    return mix(v,v1,u*u*(3-2*u))+(u*(1-u)*((1-u)*(v1-p)-u*(n-v)))/2
  })
}

export function draw(t,small=false){
 t=t%duration
 const {hx,hy,sx,sy,lean,B,z,pick,push,snap}=pose(t)
 const layers=[]
 const w=small?4.8:4.05,detail=small?3.85:3.1
 const path=(d,stroke=w,fill='black',ink='white')=>layers.push({tag:'path',stroke,fill,ink,attrs:{d:d.flat().map(v=>typeof v==='number'?round(v):v).join(' ')}})
 const open=(d,width=detail)=>path(d,width,'none')
 const circle=(x,y,r,stroke)=>layers.push({tag:'circle',stroke,fill:'black',ink:'white',attrs:{cx:round(x),cy:round(y),r}})
 const S=(u,v)=>[sx+u,sy+v]
 // Curved back, shoulder seam and the far arm, behind the book.
 path(['M',11,119,'C',10,85,S(-19,-3),S(13,-8),'L',S(24,-6),
       'C',S(32,3),S(32,14),B(85,81),'L',B(124,76),B(132,91),B(85,95),
       'Q',69,98,66,119,'Z'])
 if(!small)open(['M',S(1,-5),'Q',S(11,6),S(26,2)])
 circle(hx,hy,25,small?5:4.35)

 // Page turn. Its leading edge rises from the reader's right and falls on the left.
 const [a,b,c,d,x,y,midX,midY,nearX,nearY,e,f,g,h]=curl(z)
 const free=beat(z,-.1,0,1,1.1)
 const F=(u,v)=>B(mix(117,u,free),mix(68,v,free))
 const turn=beat(z,0,.13,.9,1)
 const leaf=['M',B(117,68),'C',F(a,b),F(c,d),F(x,y),
        'Q',F(midX,midY),F(nearX,nearY),'C',F(e,f),F(g,h),F(106,98),'Z']
 path(leaf,turn*(small?4.4:3.55),'black')
 // A short arc in the wake of the sheet indicates the flick.
 const flick=beat(z,.39,.51,.58,.76)
 const ax=Math.max(nearX+3,99), ay=nearY-9
 if(!small)open(['M',B(ax,ay),'q',-6*flick,1.6*flick,-10*flick,6.5*flick],3*flick)
 // The open edges of the pages and the tilted back cover.
 path(['M',B(81,70),'L',B(85,57),'Q',B(102,54),B(117,68),
    'Q',B(129,52),B(147,49),'L',B(144,66),B(116,85),'Z'],small?3.65:3.35)
 const cover=['M',B(81,64),'C',B(95,62),B(109,68),B(116,76),
    'Q',B(130,59),B(151,56),'L',B(139,96),
    'Q',B(121,98),B(106,110),'Q',B(104,112),B(101,110),
    'Q',B(88,103),B(69,104),'Z']
 path(cover,small?4.55:4)
 open(['M',B(116,76),'Q',B(111,95),B(104,110)],small?4.2:3.5)
 // Far hand wraps around the outside of the second cover.
 path(['M',B(142,78),'C',B(152,77),B(154,93),B(143,99),
        'C',B(135,103),B(128,98),B(130,92),'Q',B(130,90),B(135,88),
        'C',B(129,85),B(133,78),B(142,78),'Z'],small?4.6:3.7)
 if(!small)open(['M',B(134,88),'L',B(140,86)],2.8)

 // A bent sleeve resting on the desk. Wrist rises and rolls to release the page.
 const [gx,gy]=B(75+6*pick+8.5*push,89-25*pick-2*push+2*snap)
 const ex=33+3*lean+6*pick+7*push, ey=106-7*pick-6*push
 const angle=Math.atan2(gy-ey,gx-ex), ux=Math.cos(angle),uy=Math.sin(angle)
 const A=(u,v)=>[gx+u*ux-v*uy,gy+u*uy+v*ux]
 const E=(u,v)=>[ex+u*ux-v*uy,ey+u*uy+v*ux]
 path(['M',ex-11,ey,'C',ex-13,ey-13,S(-14,2),S(2,3),
       'Q',S(17,2),S(15,17),'L',ex+11,ey,'Q',ex,ey+15,ex-11,ey,'Z'])
 path(['M',A(-9,-9),'Q',A(-6,0),A(-9,10),
       'C',A(-13,12),E(4,12),E(0,12),
       'C',E(-15,12),E(-14,-11),E(-1,-11),'Q',A(-14,-11),A(-9,-9),'Z'])
 if(!small)open(['M',A(-14,-10),'Q',A(-12,1),A(-15,10)],2.8)
 path(['M',A(-8,-8),'C',A(-4,-13),A(6+4*pick,-13),A(10+4*pick,-8),
       'Q',A(12+5*pick,-4),A(9+3*pick,-2),
       'C',A(16,6),A(7,12),A(-8,9),'Q',A(-5,0),A(-8,-8),'Z'])
 if(!small)open(['M',A(9+3*pick,-2),'Q',A(5,-4),A(1,-1)],2.8)
 // A tiny recoil after leaning close, with two short motion marks.
 const blink=beat(t,3.77,3.91,4,4.17)
 for(const [i,j,m,n] of [[-26,-14,-7,-6],[-30,-3,-9,-1]])
   open(['M',hx+i,hy+j,'l',m*blink,n*blink],blink*(small?4.8:3.7))
 open(['M',6,119,'H',155],small?4.6:3.8)
 return layers
}
