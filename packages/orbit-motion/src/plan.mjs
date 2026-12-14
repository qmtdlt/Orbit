import {tau,sin,cos,at,ramp,beat,bump,art} from './cast.mjs'

export const duration = 6
export const lines = [
  { y:37, a:1.04, knee:1.205, b:1.465, hold:1.76 },
  { y:60, a:2.01, knee:2.185, b:2.385, hold:2.72 },
  { y:83, a:3.28, knee:3.525, b:3.795, hold:5.1 }
]
// Split the preview at pencil lifts. Each check ends in the resting pose
// used while waiting for the next real update from Antigravity.
export const planClips = [
  ['plan', 0, .89],
  ['planFirst', .89, lines[0].hold],
  ['planNext', lines[0].hold, lines[1].hold],
  ['planDone', lines[1].hold, lines[2].hold]
].map(([id,start,end])=>({
  id, duration:end-start, still:end-start, loop:false,
  draw:(t,small)=>draw(start+t,small)
}))

const mix=(p,q,f)=>p+(q-p)*f
const ease=(t,a,b)=>ramp(t,a,b)
const blend=(a,b,f)=>a.map((x,j)=>mix(x,b[j],f))

// An upstroke and a downstroke draw on the same path the pencil follows.
function mark(i,t){
  const {y,a,knee,b}=lines[i]
  const p=[96,y],q=[102,y+6],r=[i===2?116:114,y-(i===2?10:7)]
  const down=ease(t,a,knee),up=ease(t,knee,b)
  const corner=blend(p,q,down),tip=blend(corner,r,up)
  return {p,corner,tip,down,up}
}

// Lift clear of each check, then make a shallow U turn. The last line gives
// the writer pause, until the pencil darts back in for an emphatic finish.
function pencil(t){
  const rest=[78,74],first=[96,37],next=[96,60],final=[96,83]
  const l=lines.findIndex(({a,b})=>t>=a&&t<=b)
  if(l!==-1)return mark(l,t).tip
  function spline(a,b,k){
    const u=ease(t,a,b),v=1-u
    return k[0].map((x,j)=>x*v*v*v+3*k[1][j]*v*v*u+3*k[2][j]*v*u*u+k[3][j]*u*u*u)
  }
  if(t<1.04)return spline(.43,1.04,[rest,[84,65],[84,33],first])
  if(t<1.745)return spline(1.465,1.745,[[114,30],[121,25],[85,31],[87,48]])
  if(t<2.01)return spline(1.745,2.01,[[87,48],[87,53],[90,56],next])
  if(t<2.68)return spline(2.385,2.68,[[114,53],[120,44],[78,54],[78,68]])
  if(t<3.28){
    const doubt=bump(t,2.76,2.96,3.23)
    const [x,y]=spline(3.02,3.28,[[78,68],[76,62],[87,75],final])
    return [x-2*doubt,y+5*doubt]
  }
  if(t<4.27)return spline(3.795,4.27,[[116,73],[121,64],[83,58],[76,65]])
  const nod=bump(t,4.43,4.65,4.91)
  return [76+2*nod+2*ease(t,5.08,5.62),65+3*nod+9*ease(t,5.08,5.62)]
}

export function draw(t,small=false){
  const {path,cut,line,dot,circle,head,finish,w}=art(small)
  const flick=bump(t,.025,.19,.44)
  const drop=beat(t,.16,.63,5.32,5.88)
  const spring=bump(t,.48,.63,.78)-.47*bump(t,.68,.78,.93)
  const recoil=bump(t,5.31,5.58,5.97)
  const hit=lines.reduce((n,l,i)=>n+(i===2?1.36:1)*bump(t,l.a-.05,l.knee+.04,l.b+.055),0)
  const upswing=lines.reduce((n,l,i)=>n+(i===2?1.28:1)*bump(t,l.knee+.035,l.b+.04,l.b+.275),0)
  const row=beat(t,1.48,1.95,3.79,4.25)+beat(t,2.41,2.96,3.81,4.32)
  const peer=beat(t,2.52,2.98,3.16,3.47)
  const proud=beat(t,3.76,4.24,5.08,5.57)
  const nod=bump(t,4.36,4.59,4.89)-.18*bump(t,4.75,4.9,5.1)
  const lean=beat(t,.52,.99,3.85,4.29)
  const headX=41+4.1*lean+1.5*row+4.4*peer+2.2*hit-2.7*upswing-1.3*proud+7*nod-2.2*spring+sin(t*tau/3)
  const headY=36-4*flick+5.4*row+3*peer+3*hit-3*upswing-4*proud+11*nod+4.7*spring-3*recoil+sin(t*tau/3)
  const sx=31+.46*(headX-44),sy=60+.45*(headY-36)
  const left=85+3*flick-1.35*spring+1.6*upswing+3*recoil
  const top=15+11*(1-drop)-6*flick+2*spring+1*hit+1.4*nod-5*recoil
  const tilt=-.006+.045*flick-.03*spring+.027*upswing+.035*recoil
  const B=at(left,top,tilt)
  const P=(x,y)=>B(x-85,y-15)
  const rollY=34+65*drop+3.5*spring
  const edge=rollY+13

  // The far sleeve and a thumb pinch the paper at the top, clear of the text.
  path(['M',sx+10,sy+4,'Q',63,sy-8,P(76,29),
    'Q',P(86,22),P(92,36),'Q',P(89,73),60,86,'L',45,82,'Z'])
  // Turned-away body, dropped shoulder and collar.
  path(['M',9,119,'C',7,91,sx-19,sy-7,sx+14,sy-7,
        'Q',sx+35,sy-7,65,80,'L',69,119,'Z'])
  if(!small)line(['M',sx+1,sy-2,'Q',sx+14,sy+10,sx+27,sy+1],3)
  circle(headX,headY,25,small?9:7.6,'black','black')
  head(headX,headY)

  // The leading edge rolls down over the list, revealing the rows in sequence.
  const bow=1.1+2*flick+3*spring+3*recoil
  const paper=['M',P(84,rollY+7),'Q',P(88+bow,rollY*.55),P(84,20),
    'Q',P(83,15),P(88,15),'Q',P(115,12.5),P(144,15),'Q',P(149,15),P(149,20),
    'Q',P(151+bow,(rollY+16)*.5),P(147,rollY+8),'L',P(84,rollY+7),'Z']
  path(paper,small?4.85:4)
  for(let i=0;i<lines.length;i++){
    const {y}=lines[i]
    const reveal=ease(rollY,y+4,y+12)
    const {p,corner,tip,down}=mark(i,t)
    const bumpSize=bump(t,lines[i].b,lines[i].b+.085,lines[i].b+.22)
    const markWeight=(small?5.25:4.25)+.58*bumpSize
    const C=([x,v])=>P(x,v)
    line(['M',P(122,y+1),'h',reveal*[17,14,16][i]],(small?4.4:3.55)*reveal)
    dot(...P(97,y),reveal*(1-down)*(small?2.65:2.05))
    line(['M',C(p),'L',C(corner),C(tip)],reveal*markWeight*ease(t,lines[i].a,lines[i].a+.057))
  }
  path(['M',P(80,rollY),'Q',P(112,rollY+2),P(142,rollY),
    'C',P(150,rollY-1),P(153,edge),P(142,edge),
    'Q',P(111,edge+2),P(82,edge),'C',P(72,edge),P(71,rollY+1),P(80,rollY),'Z'],small?4.55:3.75)
  if(!small)line(['M',P(79,rollY),'C',P(88,rollY-1),P(90,edge+1),P(81,edge)],3.35)
  // Thumb stays hooked over the edge rather than travelling with the pencil.
  cut(['M',P(75,30),'C',P(72,20),P(76,11),P(84,10),
     'C',P(95,8),P(99,19),P(92,23),'Q',P(90,24.5),P(85,24.5),
     'L',P(85,33),'Q',P(79,34),P(75,30),'Z'],small?4.4:3.6,2.6)
  const dart=beat(t,.38,.48,.57,.68)
  line(['M',P(155,rollY-26),'v',-13*dart],3*dart)
  const tap=beat(t,.6,.67,.74,.86)
  for(const [x,k] of [[70,-1],[152,1]])line(['M',x,109,'l',k*4*tap,-7*tap],3*tap)

  // Anchor the nib in paper coordinates while drawing. Lift the pencil into
  // free space as the scroll closes. The fingers and sleeve share a wrist.
  const [x,y]=pencil(t)
  const [tx,ty]=blend([x,y],P(x,y),lean)
  const angle=1.10-.0155*(y-37)+.06*upswing-.035*hit+.05*peer+.13*proud-.11*nod
  const pen=at(tx,ty,-angle)
  const [gx,gy]=pen(-35,0)
  const ex=30+.32*(gx-61)+2.5*lean,ey=103-10*lean+3.4*row+1.5*hit-2*upswing
  const shoulder=at(sx,sy)
  path(['M',ex-11,ey,'C',ex-13,ey-16,shoulder(-8,5),shoulder(3,4),
    'Q',shoulder(20,3),shoulder(16,23),'L',ex+11,ey,'Q',ex,ey+14,ex-11,ey,'Z'])
  const a=Math.atan2(gy-ey,gx-ex),E=at(ex,ey,a),G=at(gx,gy,a)
  path(['M',G(-8,-10),'Q',G(-5,0),G(-8,10),'C',G(-14,12),E(10,12),E(0,12),
    'C',E(-16,12),E(-16,-12),E(0,-12),'Q',G(-14,-12),G(-8,-10),'Z'])
  if(!small)line(['M',G(-15,-11),'Q',G(-11,0),G(-16,10)],2.7)
  const pencilBody=['M',pen(0,0),'L',pen(-13,-5.1),pen(-59,-5.1),'C',pen(-66,-5.1),pen(-66,5.1),pen(-59,5.1),
    'L',pen(-13,5.1),'Z']
  cut(pencilBody,small?4.25:3.6,small?3.5:4.8)
  if(!small){
    line(['M',pen(-13,-4.75),'L',pen(-13,4.75)],2.5)
    line(['M',pen(-54,-4.9),'L',pen(-54,4.9)],2.5)
  }
  const fist=['M',G(-8,-9),'C',G(-4,-14),G(6,-13),G(10,-8),
    'Q',G(16,-3),G(11,2),'C',G(14,9),G(4,14),G(-8,9),'Q',G(-5,0),G(-8,-9),'Z']
  cut(fist,small?4.6:3.85,3.6)
  if(!small)line(['M',G(11,2),'Q',G(7,-1),G(4,1)],2.8)

  const cheer=beat(t,3.97,4.19,4.41,4.72)
  const tw=at(10,11,.18,cheer*.79)
  line(['M',tw(0,-9),'Q',tw(1,-1),tw(8,0),'Q',tw(1,1),tw(0,9),
       'Q',tw(-1,1),tw(-8,0),'Q',tw(-1,-1),tw(0,-9),'Z'],cheer*(small?4.25:2.95))
  return finish()
}
